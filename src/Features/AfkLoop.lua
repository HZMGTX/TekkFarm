--[[
	AOTR Suite :: Features / AfkLoop
	Zero-touch AFK helpers, pathfinding recovery and server / lobby routing.

	Covers
		handleStillPlaying - answers the "Are you still playing?" prompt
		antiStuck          - position watchdog with jump / impulse recovery
		collectDrops       - pickup buttons plus a small magnet for real drops
		continueRewards    - Next / Retry on the rewards screen
		AutoJoinLobby      - private server join or mission start when idle
		AutoRejoin         - reconnect after a disconnect / kick prompt
		hop                - server hopper (lowest players / ping / active)
		currentPing        - guarded read of the current server ping
		resetRejoinBackoff - clears the rejoin failure streak
		LeaveIfMorePlayers - leave the lobby when other players join

	Every action is driven by the real game interface (keyword lookups) or
	the standard Roblox APIs, all feature detected and pcall protected. When
	the game does not expose a button the helper simply reports false.
]]

return function(Ctx)
	local Util = Ctx.Util
	local Core = Ctx.Core
	local AfkLoop = {}

	local Players = game:GetService("Players")
	local TeleportService = game:GetService("TeleportService")
	local Workspace = game:GetService("Workspace")

	local SERVER_LIST_URL = "https://games.roblox.com/v1/games/%s/servers/Public?limit=100&sortOrder=Asc"

	local state = {
		stillPlaying = 0,
		stuckEvents = 0,
		stuckStreak = 0,
		dropsCollected = 0,
		hops = 0,
		lastHopReason = nil,
		lastHopAt = 0,
		rejoined = 0,
		lobbyJoins = 0,
		privateServerAttempts = 0,
		lastRewardsAction = nil,
		leaveRequested = false,
		inLobby = false,
		paused = false,
		lastError = nil,
		hopBlockedUntil = 0,
		lastHopPing = nil,
		hopCooldownSkips = 0,
		rejoinFailures = 0,
		rejoinBlockedUntil = 0,
		lastRejoinDelay = 0,
		lastRejoinAt = 0,
		rejoinCapHit = false,
		lastPing = nil,
		lastPingAt = 0,
		visited = {},
		visitedLoaded = false,
		hopVisits = 0,
		serverHistory = {},
		lastHopServer = nil,
		idleNudges = 0,
		lastIdleNudge = 0,
		rejoinTeleports = 0,
		lastPrivateCode = nil,
	}

	AfkLoop.state = state

	------------------------------------------------------------------
	-- Rate limiters
	------------------------------------------------------------------

	local limiterStillPlaying = Core.rateLimiter(1)
	local limiterDropsUi = Core.rateLimiter(0.5)
	local limiterDropScan = Core.rateLimiter(1)
	local limiterRewards = Core.rateLimiter(2)
	local limiterRejoin = Core.rateLimiter(1.5)
	local limiterJoin = Core.rateLimiter(6)
	local limiterPrivate = Core.rateLimiter(30)
	local limiterLeave = Core.rateLimiter(4)
	local limiterHopTrigger = Core.rateLimiter(5)
	local limiterFallbackTeleport = Core.rateLimiter(10)
	local limiterPing = Core.rateLimiter(5)

	local DEFAULT_DROP_RADIUS = 120
	local DEFAULT_HOP_COOLDOWN = 20
	local DEFAULT_MAX_PING = 250
	local REJOIN_BACKOFF_BASE = 2
	local REJOIN_BACKOFF_CAP = 60
	local HOP_HISTORY_FILE = "AOTRSuite/hop-history.txt"
	local HOP_HISTORY_LIMIT = 12
	local DEFAULT_DROP_STRENGTH = 90

	------------------------------------------------------------------
	-- Small helpers
	------------------------------------------------------------------

	local function settings()
		local ok, current = pcall(function()
			return Ctx.Config and Ctx.Config.Get and Ctx.Config.Get()
		end)
		if ok and type(current) == "table" then
			return current
		end
		return {}
	end

	local function isPaused()
		if Ctx.state.panic == true or Ctx.state.pausedByStealth == true then
			return true
		end
		local stealth = Ctx.Stealth
		if stealth and type(stealth.shouldPause) == "function" then
			local ok, result = pcall(stealth.shouldPause)
			if ok and result == true then
				return true
			end
		end
		return false
	end

	local function player()
		local ok, fresh = pcall(function()
			if type(Util.refreshLocalPlayer) == "function" then
				return Util.refreshLocalPlayer()
			end
			return nil
		end)
		if ok and fresh then
			return fresh
		end
		local okLocal, localPlayer = pcall(function()
			return Players.LocalPlayer
		end)
		if okLocal then
			return localPlayer
		end
		return nil
	end

	local function labelText(node)
		if not node then
			return ""
		end
		local ok, text = pcall(function()
			if node:IsA("TextLabel") or node:IsA("TextButton") then
				return node.Text or ""
			end
			if node:IsA("TextBox") then
				return node.Text or ""
			end
			return tostring(node.Name or "")
		end)
		if ok and type(text) == "string" then
			return text
		end
		return ""
	end

	local function containsAny(haystack, keywords)
		haystack = string.lower(tostring(haystack or ""))
		if haystack == "" then
			return false
		end
		for _, keyword in ipairs(keywords) do
			if string.find(haystack, string.lower(keyword), 1, true) then
				return true
			end
		end
		return false
	end

	-- Walks up from a node to the nearest ancestor that still is a GUI
	-- object, so buttons next to a prompt label can be found.
	local function ancestorContainer(node, levels)
		local current = node
		for _ = 1, levels or 4 do
			local parent = current and current.Parent
			if not parent then
				break
			end
			local isGui = false
			pcall(function()
				isGui = parent:IsA("GuiObject")
			end)
			if not isGui then
				break
			end
			current = parent
		end
		return current
	end

	local function clickFirstVisible(root, keywords)
		if not root then
			return false
		end
		local ok, matches = pcall(function()
			return Ctx.GameUI.findClickables(root, keywords, true)
		end)
		if not ok or type(matches) ~= "table" or #matches == 0 then
			return false
		end
		return Util.click(matches[1]) == true
	end

	local function playerCounts()
		local ok, list = pcall(function()
			return Players:GetPlayers()
		end)
		if not ok or type(list) ~= "table" then
			return 0, 0
		end
		local localPlayer = player()
		local other = 0
		for _, entry in ipairs(list) do
			if entry ~= localPlayer then
				other = other + 1
			end
		end
		return other, #list
	end

	local function otherPlayerCount()
		local other = playerCounts()
		return other
	end

	local function inLobby()
		local ok, inMission = pcall(function()
			return Ctx.Safety.inMission()
		end)
		if ok and inMission == true then
			return false
		end
		local okRewards, visible = pcall(function()
			return Ctx.GameUI and Ctx.GameUI.rewardsVisible()
		end)
		if okRewards and visible == true then
			return false
		end
		return true
	end

	local function interfaceRoot()
		if not Ctx.GameUI or type(Ctx.GameUI.interface) ~= "function" then
			return nil
		end
		local ok, root = pcall(function()
			return Ctx.GameUI.interface()
		end)
		if ok then
			return root
		end
		return nil
	end

	local function partPosition(part)
		if not part then
			return nil
		end
		local ok, position = pcall(function()
			return part.Position
		end)
		if ok and position ~= nil then
			return position
		end
		pcall(function()
			local cframe = part.CFrame
			if cframe and cframe.Position then
				position = cframe.Position
			end
		end)
		return position
	end

	------------------------------------------------------------------
	-- Server visit memory and hop history
	------------------------------------------------------------------

	local function nowSeconds()
		local ok, value = pcall(function()
			return os.time()
		end)
		if ok and tonumber(value) then
			return tonumber(value)
		end
		return Core.now()
	end

	local function hasFileIO()
		return type(writefile) == "function" and type(readfile) == "function"
	end

	local function loadVisited()
		if state.visitedLoaded then
			return
		end
		state.visitedLoaded = true
		if not hasFileIO() then
			return
		end
		local ok, raw = pcall(readfile, HOP_HISTORY_FILE)
		if not ok or type(raw) ~= "string" then
			return
		end
		for line in string.gmatch(raw, "[^\r\n]+") do
			local id, at = string.match(line, "^([^|]+)|([%-%d%.]+)$")
			if id and at then
				state.visited[id] = tonumber(at) or nowSeconds()
			end
		end
	end

	local function trimVisited(limit)
		limit = Util.clamp(tonumber(limit) or 12, 1, 200)
		local entries = {}
		for id, at in pairs(state.visited) do
			table.insert(entries, { id = id, at = at })
		end
		if #entries <= limit then
			return
		end
		table.sort(entries, function(a, b)
			if a.at ~= b.at then
				return a.at > b.at
			end
			return tostring(a.id) < tostring(b.id)
		end)
		for index = limit + 1, #entries do
			state.visited[entries[index].id] = nil
		end
	end

	local function saveVisited()
		if not hasFileIO() then
			return false
		end
		local lines = {}
		for id, at in pairs(state.visited) do
			if type(id) == "string" and type(at) == "number" then
				table.insert(lines, id .. "|" .. string.format("%.0f", at))
			end
		end
		table.sort(lines)
		local body = table.concat(lines, "\n")
		local ok, result = pcall(writefile, HOP_HISTORY_FILE, body)
		if not ok or result == false then
			pcall(function()
				if type(makefolder) == "function" then
					makefolder("AOTRSuite")
				end
			end)
			ok, result = pcall(writefile, HOP_HISTORY_FILE, body)
		end
		return ok and result ~= false
	end

	local function pushServerHistory(entry)
		table.insert(state.serverHistory, entry)
		while #state.serverHistory > HOP_HISTORY_LIMIT do
			table.remove(state.serverHistory, 1)
		end
		state.lastHopServer = entry
		state.hopVisits = state.hopVisits + 1
	end

	-- Records a server id with its visit time so later hops can skip it.
	AfkLoop.rememberServer = function(jobId, info)
		if type(jobId) ~= "string" or jobId == "" then
			return false
		end
		loadVisited()
		local nowSec = nowSeconds()
		state.visited[jobId] = nowSec
		trimVisited(settings().HopBlacklistSize)
		saveVisited()
		pushServerHistory({
			id = jobId,
			at = nowSec,
			reason = info and info.reason or nil,
			ping = info and tonumber(info.ping) or nil,
			playing = info and tonumber(info.playing) or nil,
			capacity = info and tonumber(info.capacity) or nil,
		})
		return true
	end

	AfkLoop.isVisited = function(jobId, minutesOverride)
		if type(jobId) ~= "string" then
			return false
		end
		loadVisited()
		local at = state.visited[jobId]
		if at == nil then
			return false
		end
		local settingsNow = settings()
		local minutes = Util.clamp(tonumber(minutesOverride) or tonumber(settingsNow.HopBlacklistMinutes) or 15, 1, 720)
		if nowSeconds() - at > minutes * 60 then
			state.visited[jobId] = nil
			return false
		end
		return true
	end

	AfkLoop.visitedCount = function()
		loadVisited()
		local count = 0
		for _ in pairs(state.visited) do
			count = count + 1
		end
		return count
	end

	AfkLoop.history = function()
		local out = {}
		for index, entry in ipairs(state.serverHistory) do
			out[index] = entry
		end
		return out
	end

	AfkLoop.clearHopHistory = function()
		state.visited = {}
		state.visitedLoaded = true
		state.serverHistory = {}
		state.lastHopServer = nil
		state.hopVisits = 0
		if type(delfile) == "function" then
			pcall(delfile, HOP_HISTORY_FILE)
		elseif hasFileIO() then
			pcall(writefile, HOP_HISTORY_FILE, "")
		end
		return true
	end

	AfkLoop.hopSummary = function()
		loadVisited()
		local lines = {}
		table.insert(lines, string.format(
			"Hops: %d | visited: %d | cooldown skips: %d",
			state.hops,
			AfkLoop.visitedCount(),
			state.hopCooldownSkips
		))
		local last = state.lastHopServer
		if type(last) == "table" then
			table.insert(lines, string.format(
				"Last hop: %s (%s) ping=%s players=%s",
				tostring(last.id),
				tostring(last.reason or "manual"),
				tostring(last.ping or "?"),
				last.playing ~= nil and (tostring(last.playing) .. "/" .. tostring(last.capacity or "?")) or "?"
			))
		else
			table.insert(lines, "Last hop: none")
		end
		return table.concat(lines, "\n")
	end

	-- Anti idle key tap. The game's own idle check is handled by
	-- handleStillPlaying; this keeps the Roblox idle timer from firing
	-- when no prompt is visible at all.
	AfkLoop.nudgeIdle = function(force)
		local settingsNow = settings()
		if settingsNow.IdleNudge ~= true then
			return false
		end
		local interval = Util.clamp(tonumber(settingsNow.IdleNudgeInterval) or 120, 10, 600)
		local now = Core.now()
		if force ~= true and state.lastIdleNudge > 0 and now - state.lastIdleNudge < interval then
			return false
		end
		state.lastIdleNudge = now
		local keyCode = nil
		if Enum and Enum.KeyCode then
			keyCode = Enum.KeyCode.LeftShift or Enum.KeyCode.Space
		end
		if keyCode == nil then
			-- Fallback for environments without the key enum.
			keyCode = "LeftShift"
		end
		if type(Util.pressKey) ~= "function" then
			return false
		end
		local ok, sent = pcall(Util.pressKey, keyCode, 0.05)
		if ok and sent == true then
			state.idleNudges = state.idleNudges + 1
			return true
		end
		return false
	end

	------------------------------------------------------------------
	-- "Are you still playing?" prompt
	------------------------------------------------------------------

	local STILL_PROMPT_WORDS = { "still playing", "still here", "are you still", "are you there", "idle check", "afk check" }
	local STILL_ANSWER_WORDS = { "Yes", "Continue", "Stay", "Still Here", "Keep Playing", "I'm Here", "Im Here", "Play" }

	AfkLoop.handleStillPlaying = function()
		local settingsNow = settings()
		if settingsNow.AutoStillPlaying ~= true then
			return false
		end
		if not Ctx.GameUI then
			return false
		end

		-- The known path used by Tekkit Hub first (cheap, so it is checked
		-- on every tick before the scan limiter).
		local okKnown, known = pcall(function()
			return Ctx.GameUI.find("Playing")
		end)
		if okKnown and known then
			local okYes, yes = pcall(function()
				return known:FindFirstChild("Yes")
			end)
			if okYes and yes and Util.isVisible(yes) and Util.click(yes) then
				state.stillPlaying = state.stillPlaying + 1
				return true
			end
		end

		if not limiterStillPlaying() then
			return false
		end

		local root = interfaceRoot()
		if not root then
			return false
		end

		-- A visible clickable that itself is the prompt.
		local okDirect, direct = pcall(function()
			return Ctx.GameUI.findClickables(root, STILL_PROMPT_WORDS, true)
		end)
		if okDirect and type(direct) == "table" and #direct > 0 then
			if Util.click(direct[1]) then
				state.stillPlaying = state.stillPlaying + 1
				return true
			end
		end

		-- A prompt label with an answer button near it.
		local prompt = nil
		pcall(function()
			prompt = Util.findDeep(root, function(node)
				if not (node:IsA("TextLabel") or node:IsA("TextButton")) then
					return false
				end
				if not Util.isVisible(node) then
					return false
				end
				return containsAny(labelText(node), STILL_PROMPT_WORDS)
			end, 12)
		end)
		if not prompt then
			return false
		end

		local container = ancestorContainer(prompt, 4)
		for _, searchRoot in ipairs({ container, prompt, root }) do
			local okMatches, matches = pcall(function()
				return Ctx.GameUI.findClickables(searchRoot, STILL_ANSWER_WORDS, true)
			end)
			if okMatches and type(matches) == "table" then
				for _, button in ipairs(matches) do
					if Util.click(button) then
						state.stillPlaying = state.stillPlaying + 1
						return true
					end
				end
			end
		end
		return false
	end

	------------------------------------------------------------------
	-- Anti stuck watchdog
	------------------------------------------------------------------

	local watch = {
		root = nil,
		position = nil,
		since = 0,
		lastRecovery = 0,
	}

	local function recordStat(name, amount)
		local stats = Ctx.Stats
		if not stats then
			return
		end
		if type(stats.record) == "function" then
			pcall(stats.record, name, amount or 1)
		elseif type(stats.session) == "table" then
			stats.session[name] = (tonumber(stats.session[name]) or 0) + (amount or 1)
		end
	end

	AfkLoop.antiStuck = function()
		local settingsNow = settings()
		-- Kaitun Loop is the auto play switch: it runs the farm without
		-- turning AutoFarm on, so anti-stuck has to follow it as well.
		if settingsNow.AntiStuck ~= true or (settingsNow.AutoFarm ~= true and settingsNow.Kaitun ~= true) then
			watch.root = nil
			watch.position = nil
			state.stuckStreak = 0
			return false
		end
		if isPaused() then
			watch.root = nil
			watch.position = nil
			return false
		end

		local _, root, humanoid = Core.player()
		if not root then
			watch.root = nil
			watch.position = nil
			return false
		end
		local rootPos = partPosition(root)
		if not rootPos then
			watch.root = nil
			watch.position = nil
			return false
		end

		local target = Ctx.state.target
		local targetPos = nil
		if type(target) == "table" and target.nape then
			targetPos = partPosition(target.nape)
		end

		local now = Core.now()
		local timeout = Util.clamp(tonumber(settingsNow.AntiStuckTimeout) or 3, 1, 15)

		-- A new character after a respawn or a teleport is a fresh start,
		-- never a stuck position from the old rig.
		if watch.root ~= root then
			watch.root = root
			watch.position = rootPos
			watch.since = now
			state.stuckStreak = 0
			return false
		end

		if not targetPos then
			watch.position = rootPos
			watch.since = now
			return false
		end

		local distance = Core.vec.distance(rootPos, targetPos)
		if distance <= 30 then
			watch.position = rootPos
			watch.since = now
			state.stuckStreak = 0
			return false
		end

		if watch.position == nil then
			watch.position = rootPos
			watch.since = now
			return false
		end

		if Core.vec.distance(rootPos, watch.position) >= 2 then
			watch.position = rootPos
			watch.since = now
			state.stuckStreak = 0
			return false
		end

		if now - watch.since < timeout then
			return false
		end
		if now - watch.lastRecovery < 1 then
			return false
		end
		watch.lastRecovery = now
		watch.position = rootPos
		watch.since = now

		-- Recovery 1: jump.
		local keyCode = Enum.KeyCode and Enum.KeyCode.Space
		if keyCode then
			pcall(function()
				Util.pressKey(keyCode, 0.05)
			end)
			pcall(function()
				if humanoid and Enum.HumanoidStateType and Enum.HumanoidStateType.Jumping then
					humanoid:ChangeState(Enum.HumanoidStateType.Jumping)
				end
			end)
		end

		-- Recovery 2: a small nudge towards the target.
		local flat = Core.vec.flat(Core.vec.sub(targetPos, rootPos))
		local direction = Core.vec.unit(flat)
		if Core.vec.magnitude(direction) < 1e-6 then
			direction = Core.vec.new(1, 0, 0)
		end
		local impulse = Core.vec.add(Core.vec.scale(direction, 80), Core.vec.new(0, 60, 0))
		impulse = Core.vec.clampMagnitude(impulse, 200)
		if Core.vec.isFinite(impulse) then
			pcall(function()
				root.AssemblyLinearVelocity = impulse
			end)
		end

		state.stuckEvents = state.stuckEvents + 1
		state.stuckStreak = state.stuckStreak + 1
		recordStat("stuckRecoveries", 1)
		if state.stuckStreak >= 3 then
			Ctx.state.antiStuckSignal = Core.now()
		end
		return true
	end

	------------------------------------------------------------------
	-- Drop collection
	------------------------------------------------------------------

	local DROP_UI_WORDS = { "Collect", "Pickup", "Pick Up", "Take" }
	local DROP_OBJECT_WORDS = { "drop", "loot", "orb", "pickup", "reward" }
	local DROP_SCAN_LIMIT = 6000
	local DROP_RADIUS = DEFAULT_DROP_RADIUS

	-- The magnet radius comes from DropMagnetRadius when it is set and
	-- falls back to the classic 120 studs otherwise.
	local function magnetRadius(settingsNow)
		local value = tonumber(settingsNow.DropMagnetRadius)
		if value == nil then
			return DROP_RADIUS
		end
		return Util.clamp(value, 10, 500)
	end

	local function hasDropWord(name)
		local lowered = string.lower(tostring(name or ""))
		for _, word in ipairs(DROP_OBJECT_WORDS) do
			if string.find(lowered, word, 1, true) then
				return true
			end
		end
		return false
	end

	local function isDropObject(node)
		if not node then
			return false
		end
		local okPart, isPart = pcall(function()
			return node:IsA("BasePart")
		end)
		if not okPart or not isPart then
			return false
		end
		if hasDropWord(node.Name) then
			return true
		end
		-- Loot inside a Drop / Loot folder counts too.
		local parent = node.Parent
		for _ = 1, 2 do
			if not parent or parent == Workspace then
				break
			end
			if hasDropWord(parent.Name) then
				return true
			end
			parent = parent.Parent
		end
		return false
	end

	local function collectFromUi()
		if not Ctx.GameUI then
			return 0
		end
		local root = interfaceRoot()
		if not root then
			return 0
		end
		local okMatches, matches = pcall(function()
			return Ctx.GameUI.findClickables(root, DROP_UI_WORDS, true)
		end)
		if not okMatches or type(matches) ~= "table" then
			return 0
		end
		local count = 0
		for _, button in ipairs(matches) do
			local label = labelText(button)
			local container = ancestorContainer(button, 2)
			local context = label .. " " .. labelText(container)
			if containsAny(context, { "drop", "loot", "reward", "item", "orb", "pickup", "collect all" }) then
				if Util.click(button) then
					count = count + 1
					if count >= 5 then
						break
					end
				end
			end
		end
		return count
	end

	local function collectDropCandidates(rootPos, maxDistance, limit)
		local candidates = {}
		local ok, descendants = pcall(function()
			return Workspace:GetDescendants()
		end)
		if not ok or type(descendants) ~= "table" then
			return candidates
		end
		local inspected = 0
		for _, node in ipairs(descendants) do
			inspected = inspected + 1
			if inspected > DROP_SCAN_LIMIT then
				break
			end
			if isDropObject(node) then
				local position = partPosition(node)
				if position then
					local distance = Core.vec.distance(rootPos, position)
					if distance <= maxDistance and distance > 2 then
						table.insert(candidates, { node = node, position = position, distance = distance, order = inspected })
					end
				end
			end
		end
		table.sort(candidates, function(a, b)
			if a.distance ~= b.distance then
				return a.distance < b.distance
			end
			return a.order < b.order
		end)
		local out = {}
		for index = 1, math.min(limit, #candidates) do
			out[index] = candidates[index]
		end
		return out
	end

	local function magnetDrops(root, rootPos, radius, count, strength)
		local limit = Util.clamp(math.floor(tonumber(count) or 1), 1, 5)
		local power = Util.clamp(tonumber(strength) or DEFAULT_DROP_STRENGTH, 10, 600)
		local candidates = collectDropCandidates(rootPos, tonumber(radius) or DROP_RADIUS, limit)
		if #candidates == 0 then
			return 0
		end

		-- Do not pull the player out of a close fight.
		local target = Ctx.state.target
		if type(target) == "table" and target.nape then
			local targetPos = partPosition(target.nape)
			if targetPos and Core.vec.distance(rootPos, targetPos) < 40 then
				return 0
			end
		end

		local okVelocity, current = pcall(function()
			return root.AssemblyLinearVelocity
		end)
		local base = (okVelocity and current) or Core.vec.new(0, 0, 0)
		local maxDistance = tonumber(radius) or DROP_RADIUS
		local pull = Core.vec.new(0, 0, 0)
		local moved = 0
		for _, candidate in ipairs(candidates) do
			local direction = Core.vec.unit(Core.vec.sub(candidate.position, rootPos))
			if Core.vec.magnitude(direction) > 1e-6 then
				local falloff = 1
				if maxDistance > 0 then
					falloff = math.max(0.35, 1 - (candidate.distance / maxDistance) * 0.65)
				end
				pull = Core.vec.add(pull, Core.vec.scale(direction, power * falloff))
				moved = moved + 1
			end
		end
		if moved == 0 then
			return 0
		end
		local goal = Core.vec.add(Core.vec.flat(base), pull)
		goal = Core.vec.clampMagnitude(goal, 200)
		if Core.vec.isFinite(goal) then
			pcall(function()
				root.AssemblyLinearVelocity = goal
			end)
		end
		return moved
	end

	AfkLoop.collectDrops = function()
		local count = 0
		if limiterDropsUi() then
			local okUi, uiCount = pcall(collectFromUi)
			if okUi and type(uiCount) == "number" then
				count = count + uiCount
			end
		end
		if limiterDropScan() then
			local okPlayer, _, root = pcall(Core.player)
			local rootPos = okPlayer and root and partPosition(root) or nil
			if root and rootPos then
				local settingsNow = settings()
				local radius = magnetRadius(settingsNow)
				local sweep = math.floor(tonumber(settingsNow.DropSweepCount) or 1)
				local strength = tonumber(settingsNow.DropMagnetStrength) or DEFAULT_DROP_STRENGTH
				local okMagnet, moved = pcall(magnetDrops, root, rootPos, radius, sweep, strength)
				if okMagnet and tonumber(moved) and moved > 0 then
					count = count + moved
				end
			end
		end
		if count > 0 then
			state.dropsCollected = state.dropsCollected + count
			recordStat("dropsCollected", count)
		end
		return count
	end

	------------------------------------------------------------------
	-- Rewards screen: next stage or retry
	------------------------------------------------------------------

	AfkLoop.continueRewards = function()
		if not Ctx.GameUI then
			return false
		end
		local okVisible, visible = pcall(function()
			return Ctx.GameUI.rewardsVisible()
		end)
		if not okVisible or visible ~= true then
			return false
		end
		if not limiterRewards() then
			return false
		end

		local okRoot, rewardsRoot = pcall(function()
			return Ctx.GameUI.rewards() or Ctx.GameUI.interface()
		end)
		if not okRoot then
			rewardsRoot = nil
		end
		local policy = tostring(settings().NextStagePolicy or "Next Then Retry")
		local function tryNext()
			local nextWords = { "Next Stage", "Next", "Continue", "Proceed" }
			if clickFirstVisible(rewardsRoot, nextWords) then
				state.lastRewardsAction = "next"
				return true
			end
			return false
		end
		local function tryRetry()
			local okRetry, retry = pcall(function()
				return Ctx.GameUI.retryButton()
			end)
			if okRetry and retry then
				local title = retry:FindFirstChild("Title")
				local titleText = title and labelText(title) or labelText(retry)
				if not string.find(string.lower(titleText), "starting", 1, true) then
					if Util.click(retry) then
						state.lastRewardsAction = "retry"
						return true
					end
				end
			end
			return false
		end

		if policy == "Always Retry" then
			return tryRetry()
		elseif policy == "Always Next" then
			return tryNext()
		end
		if tryNext() then
			return true
		end
		if policy == "Stop If No Next" then
			return false
		end
		return tryRetry()
	end

	------------------------------------------------------------------
	-- Lobby joining
	------------------------------------------------------------------

	local function tryPrivateServer(code)
		local current = player()
		if not current then
			return false
		end
		if not limiterPrivate() then
			return false
		end
		state.privateServerAttempts = state.privateServerAttempts + 1
		local ok = pcall(function()
			TeleportService:TeleportToPrivateServer(game.PlaceId, code, { current })
		end)
		return ok
	end

	AfkLoop.joinLobby = function()
		local settingsNow = settings()
		local current = player()
		if not current then
			return false
		end

		local code = tostring(settingsNow.PrivateServerCode or "")
		code = code:match("^%s*(.-)%s*$")
		-- A different code starts a fresh attempt budget, so the 3 try
		-- limit does not stick forever after a code change.
		if state.lastPrivateCode ~= code then
			state.lastPrivateCode = code
			state.privateServerAttempts = 0
		end
		if code ~= "" and code ~= "-" and state.privateServerAttempts < 3 then
			return tryPrivateServer(code)
		end

		local autoStart = Ctx.AutoStart
		if settingsNow.AutoStart ~= true and autoStart and type(autoStart.startMission) == "function" then
			if not limiterJoin() then
				return false
			end
			local ok, started = pcall(autoStart.startMission)
			if ok and started == true then
				state.lobbyJoins = state.lobbyJoins + 1
				return true
			end
		end
		return false
	end

	------------------------------------------------------------------
	-- Rejoin after a disconnect / kick prompt
	------------------------------------------------------------------

	local DISCONNECT_WORDS = { "disconnected", "kicked", "connection lost", "you have been disconnected" }
	local REJOIN_WORDS = { "Reconnect", "Rejoin", "Reconnect Now", "OK", "Continue" }

	local function findDisconnectPrompt()
		if not Ctx.GameUI then
			return nil
		end
		local root = interfaceRoot()
		if not root then
			return nil
		end
		local ok, found = pcall(function()
			return Util.findDeep(root, function(node)
				if not (node:IsA("TextLabel") or node:IsA("TextButton")) then
					return false
				end
				if not Util.isVisible(node) then
					return false
				end
				return containsAny(labelText(node), DISCONNECT_WORDS)
			end, 12)
		end)
		if ok then
			return found
		end
		return nil
	end

	AfkLoop.resetRejoinBackoff = function()
		state.rejoinFailures = 0
		state.rejoinBlockedUntil = 0
		state.lastRejoinDelay = 0
		state.rejoinCapHit = false
	end

	AfkLoop.resetPrivateServerAttempts = function()
		state.privateServerAttempts = 0
		return true
	end

	-- With RejoinBackoff on, every failed rejoin waits longer (2, 4, 8 ...
	-- seconds, capped at 60) and the streak stops at RejoinMaxAttempts.
	AfkLoop.handleRejoin = function()
		local settingsNow = settings()
		local now = Core.now()
		local backoffEnabled = settingsNow.RejoinBackoff == true
		local maxAttempts = Util.clamp(tonumber(settingsNow.RejoinMaxAttempts) or 5, 1, 20)

		if backoffEnabled then
			-- The cap is final: once the streak reached the limit the
			-- loop stops even if the last delay has not run out yet.
			if state.rejoinFailures >= maxAttempts then
				if state.rejoinCapHit ~= true then
					state.rejoinCapHit = true
					state.lastError = "rejoin attempt cap reached"
					local webhook = Ctx.Webhook
					if webhook and type(webhook.alert) == "function" then
						pcall(webhook.alert, "Disconnect", "Auto rejoin paused", { "Attempt cap reached: " .. tostring(maxAttempts) })
					end
				end
				return false
			end
			if state.rejoinBlockedUntil > 0 and now < state.rejoinBlockedUntil then
				return false
			end
		end
		if not limiterRejoin() then
			return false
		end
		local prompt = findDisconnectPrompt()
		if not prompt then
			-- Without a prompt for a while the old failure streak is stale.
			if state.rejoinFailures > 0 and now - (state.lastRejoinAt or 0) > 60 then
				AfkLoop.resetRejoinBackoff()
			end
			return false
		end

		state.lastRejoinAt = now
		local function succeeded(method)
			state.rejoined = state.rejoined + 1
			state.lastError = nil
			AfkLoop.resetRejoinBackoff()
			local webhook = Ctx.Webhook
			if webhook and type(webhook.alert) == "function" then
				pcall(webhook.alert, "Disconnect", "Disconnected from the server", { method })
			end
			return true
		end

		local function failed()
			if not backoffEnabled then
				return false
			end
			state.rejoinFailures = state.rejoinFailures + 1
			local exponent = math.min(state.rejoinFailures, 5)
			local delay = math.min(REJOIN_BACKOFF_CAP, REJOIN_BACKOFF_BASE ^ exponent)
			state.lastRejoinDelay = delay
			state.rejoinBlockedUntil = Core.now() + delay
			return false
		end

		local container = ancestorContainer(prompt, 4)
		for _, searchRoot in ipairs({ container, interfaceRoot() }) do
			if searchRoot and clickFirstVisible(searchRoot, REJOIN_WORDS) then
				return succeeded("Auto rejoin clicked.")
			end
		end

		local current = player()
		if current and limiterFallbackTeleport() then
			local okTeleport, message = AfkLoop.teleportRejoin(current)
			if okTeleport then
				return succeeded(message or "Fallback teleport started.")
			end
		end
		return failed()
	end

	------------------------------------------------------------------
	-- Server hop
	------------------------------------------------------------------

	local function fetchServerList()
		local url = string.format(SERVER_LIST_URL, tostring(game.PlaceId))
		local body = nil
		local ok, result = pcall(function()
			return game:HttpGet(url)
		end)
		if ok and type(result) == "string" and #result > 0 then
			body = result
		end
		if not body then
			local response = Util.httpRequest({ Url = url, Method = "GET" })
			if type(response) == "table" then
				local candidate = response.Body or response.body or response.Text or response.text
				if type(candidate) == "string" and #candidate > 0 then
					body = candidate
				end
			end
		end
		if not body then
			return nil
		end
		local decoded = Util.jsonDecode(body)
		if type(decoded) ~= "table" or type(decoded.data) ~= "table" then
			return nil
		end
		return decoded.data
	end

	local function serverMetrics(server)
		local playing = tonumber(server.playing) or 0
		local capacity = tonumber(server.maxPlayers) or 0
		local ping = tonumber(server.ping)
		local load = capacity > 0 and math.min(1, math.max(0, playing / capacity)) or 1
		local pingNorm = ping and math.min(1, math.max(0, ping / 1000)) or 1
		return playing, capacity, ping, load, pingNorm
	end

	-- Smart hop scoring, lower is better: ping weight and player load are
	-- blended per mode, so one quiet but very laggy server does not win
	-- over a balanced one.
	AfkLoop.scoreServer = function(server, mode, settingsNow)
		if type(server) ~= "table" then
			return math.huge
		end
		local currentSettings = settingsNow or settings()
		local _, _, _, load, pingNorm = serverMetrics(server)
		local weight = Util.clamp(tonumber(currentSettings.HopPingWeight) or 1, 0, 10)
		local selectedMode = mode or currentSettings.ServerHopMode
		if selectedMode == "Active Event" then
			return (1 - load) * 2 + pingNorm * weight * 0.5
		elseif selectedMode == "Lowest Ping" then
			return pingNorm * (1 + weight * 2) + load * 0.5
		end
		return load + pingNorm * weight * 0.5
	end

	AfkLoop.rankServers = function(servers, settingsNow)
		local currentSettings = settingsNow or settings()
		local mode = currentSettings.ServerHopMode
		local avoid = currentSettings.HopAvoidVisited == true
		local minutes = tonumber(currentSettings.HopBlacklistMinutes) or 15
		local ranked = {}
		for _, server in ipairs(servers or {}) do
			if type(server) == "table" and type(server.id) == "string" and server.id ~= "" and server.id ~= game.JobId then
				if not (avoid and AfkLoop.isVisited(server.id, minutes)) then
					table.insert(ranked, {
						server = server,
						score = AfkLoop.scoreServer(server, mode, currentSettings),
					})
				end
			end
		end
		table.sort(ranked, function(a, b)
			if a.score ~= b.score then
				return a.score < b.score
			end
			return tostring(a.server.id) < tostring(b.server.id)
		end)
		return ranked
	end

	local function chooseServer(servers, mode, settingsNow)
		local currentSettings = settingsNow or settings()
		local eligible = {}
		local visited = {}
		local minutes = tonumber(currentSettings.HopBlacklistMinutes) or 15
		local avoid = currentSettings.HopAvoidVisited == true
		for _, server in ipairs(servers) do
			if type(server) == "table" and type(server.id) == "string" and server.id ~= "" and server.id ~= game.JobId then
				if avoid and AfkLoop.isVisited(server.id, minutes) then
					table.insert(visited, server)
				else
					table.insert(eligible, server)
				end
			end
		end
		-- If every other server was visited, ignore the memory instead of
		-- falling back to a blind teleport.
		if #eligible == 0 and #visited > 0 then
			for _, server in ipairs(visited) do
				table.insert(eligible, server)
			end
		end
		if currentSettings.SmartHopScoring == true then
			local bestSmart = nil
			local bestScore = math.huge
			for _, server in ipairs(eligible) do
				if type(server) == "table" and type(server.id) == "string" and server.id ~= "" and server.id ~= game.JobId then
					local score = AfkLoop.scoreServer(server, mode, currentSettings)
					if score < bestScore or (score == bestScore and (bestSmart == nil or tostring(server.id) < tostring(bestSmart.id))) then
						bestSmart = server
						bestScore = score
					end
				end
			end
			return bestSmart
		end
		local best = nil
		local bestPrimary = nil
		local bestSecondary = nil
		for _, server in ipairs(eligible) do
			if type(server) == "table" and type(server.id) == "string" and server.id ~= "" and server.id ~= game.JobId then
				local playing = tonumber(server.playing) or 0
				local capacity = tonumber(server.maxPlayers) or 0
				local ping = tonumber(server.ping) or 9999
				local primary, secondary
				if mode == "Lowest Ping" then
					primary = ping
					secondary = playing
				elseif mode == "Active Event" then
					-- Fuller servers are the active ones; capacity ratio first.
					local ratio = capacity > 0 and (playing / capacity) or 0
					primary = -ratio
					secondary = ping
				else
					primary = playing
					secondary = ping
				end
				if best == nil
					or primary < bestPrimary
					or (primary == bestPrimary and secondary < bestSecondary) then
					best = server
					bestPrimary = primary
					bestSecondary = secondary
				end
			end
		end
		return best
	end

	-- Current server ping in milliseconds, when the engine exposes it. The
	-- Stats service only exists in the real game, so everything is feature
	-- detected and a failure just returns nil.
	AfkLoop.currentPing = function(force)
		local now = Core.now()
		if force ~= true and state.lastPing ~= nil and now - state.lastPingAt < 5 then
			return state.lastPing
		end
		if force ~= true and not limiterPing() then
			return state.lastPing
		end
		local value = nil
		pcall(function()
			local statsService = game:GetService("Stats")
			local network = statsService and statsService.Network
			local item = network and network.ServerStatsItem and network.ServerStatsItem["Data Ping"]
			if item then
				-- GetValue is plugin security on real clients; the string
				-- getter works from a normal client script.
				local ping = nil
				if type(item.GetValueString) == "function" then
					ping = tonumber(item:GetValueString())
				elseif type(item.GetValue) == "function" then
					ping = tonumber(item:GetValue())
				end
				if ping and ping > 0 then
					value = ping
				end
			end
		end)
		if value == nil then
			-- Fallback: the player latency getter returns seconds.
			pcall(function()
				local current = player()
				if current and type(current.GetNetworkPing) == "function" then
					local seconds = tonumber(current:GetNetworkPing())
					if seconds and seconds > 0 then
						value = seconds * 1000
					end
				end
			end)
		end
		state.lastPing = value
		state.lastPingAt = now
		return value
	end

	local function buildEligibleServers(servers, settingsNow, maxPlayersLimit, checkPing, maxPing)
		local eligible = {}
		for _, server in ipairs(servers) do
			if type(server) == "table" then
				local playing = tonumber(server.playing) or 0
				local capacity = tonumber(server.maxPlayers) or 0
				local ping = tonumber(server.ping)
				local full = capacity > 0 and playing >= capacity
				-- "Active Event" prefers fuller servers, so only the other
				-- modes filter out crowded ones.
				local crowded = settingsNow.ServerHopMode ~= "Active Event" and playing > maxPlayersLimit
				local laggy = checkPing and ping ~= nil and ping > maxPing
				if not full and not crowded and not laggy then
					table.insert(eligible, server)
				end
			end
		end
		return eligible
	end

	AfkLoop.rejoinTarget = function(settingsNow)
		local currentSettings = settingsNow or settings()
		local policy = tostring(currentSettings.RejoinTarget or "Public Server")
		local code = tostring(currentSettings.PrivateServerCode or ""):match("^%s*(.-)%s*$")
		if policy == "Private Server If Set" and code ~= "" and code ~= "-" then
			return "private", code
		end
		if policy == "Best Server" then
			return "best", nil
		end
		return "public", nil
	end

	-- Teleport used when a rejoin prompt is handled. The policy decides
	-- between the private server, the best listed server and a fresh server.
	AfkLoop.teleportRejoin = function(current)
		if not current then
			return false, "no player"
		end
		local settingsNow = settings()
		local target, code = AfkLoop.rejoinTarget(settingsNow)
		if target == "private" then
			local ok = pcall(function()
				TeleportService:TeleportToPrivateServer(game.PlaceId, code, { current })
			end)
			if ok then
				state.rejoinTeleports = state.rejoinTeleports + 1
				state.privateServerAttempts = state.privateServerAttempts + 1
				return true, "Private server teleport started."
			end
		elseif target == "best" then
			local okServers, servers = pcall(fetchServerList)
			if okServers and type(servers) == "table" then
				local maxPlayersLimit = Util.clamp(tonumber(settingsNow.ServerHopMaxPlayers) or 3, 1, 20)
				local maxPing = Util.clamp(tonumber(settingsNow.MaxPing) or DEFAULT_MAX_PING, 50, 1000)
				local eligible = buildEligibleServers(servers, settingsNow, maxPlayersLimit, settingsNow.HopPingCheck == true, maxPing)
				local chosen = chooseServer(eligible, settingsNow.ServerHopMode, settingsNow)
				if chosen then
					local ok = pcall(function()
						TeleportService:TeleportToPlaceInstance(game.PlaceId, chosen.id, current)
					end)
					if ok then
						state.rejoinTeleports = state.rejoinTeleports + 1
						pushServerHistory({
							id = chosen.id,
							at = nowSeconds(),
							reason = "rejoin",
							ping = tonumber(chosen.ping),
							playing = tonumber(chosen.playing),
							capacity = tonumber(chosen.maxPlayers),
						})
						return true, "Best server teleport started."
					end
				end
			end
		end
		local ok = pcall(function()
			TeleportService:Teleport(game.PlaceId, current)
		end)
		if ok then
			state.rejoinTeleports = state.rejoinTeleports + 1
			return true, "Fallback teleport started."
		end
		return false, "teleport failed"
	end

	-- Decides why the loop should hop right now. Shared by update and the
	-- manual helpers so the rules stay in one place.
	AfkLoop.hopReason = function(settingsNow)
		local currentSettings = settingsNow or settings()
		local other, total = playerCounts()
		local limit = tonumber(currentSettings.ServerHopMaxPlayers) or 3
		if state.leaveRequested then
			return "leave"
		end
		if other > limit then
			return "population"
		end
		if currentSettings.HopOnLowPlayers == true then
			local minimum = Util.clamp(tonumber(currentSettings.HopMinPlayers) or 0, 0, 50)
			if minimum > 0 and total > 0 and total < minimum then
				return "lowpop"
			end
		end
		if currentSettings.HopPingCheck == true then
			local ping = AfkLoop.currentPing(false)
			local maxPing = Util.clamp(tonumber(currentSettings.MaxPing) or DEFAULT_MAX_PING, 50, 1000)
			if ping ~= nil and ping > maxPing then
				return "ping"
			end
		end
		return nil
	end

	AfkLoop.hop = function(reason)
		local settingsNow = settings()
		local now = Core.now()
		local cooldown = Util.clamp(tonumber(settingsNow.HopCooldown) or DEFAULT_HOP_COOLDOWN, 5, 600)
		if state.lastHopAt and state.lastHopAt > 0 and now - state.lastHopAt < cooldown then
			state.hopBlockedUntil = state.lastHopAt + cooldown
			state.hopCooldownSkips = state.hopCooldownSkips + 1
			return false
		end
		state.hopBlockedUntil = 0
		local current = player()
		if not current then
			return false
		end

		local checkPing = settingsNow.HopPingCheck == true
		local maxPing = Util.clamp(tonumber(settingsNow.MaxPing) or DEFAULT_MAX_PING, 50, 1000)
		local servers = fetchServerList()
		if type(servers) == "table" then
			local maxPlayersLimit = Util.clamp(tonumber(settingsNow.ServerHopMaxPlayers) or 3, 1, 20)
			local eligible = buildEligibleServers(servers, settingsNow, maxPlayersLimit, checkPing, maxPing)
			if #eligible == 0 and checkPing then
				-- Every server is above MaxPing, so the ping filter is
				-- relaxed instead of blocking the hop forever.
				eligible = buildEligibleServers(servers, settingsNow, maxPlayersLimit, false, maxPing)
			end
			local chosen = chooseServer(eligible, settingsNow.ServerHopMode)
			if chosen then
				local ok = pcall(function()
					TeleportService:TeleportToPlaceInstance(game.PlaceId, chosen.id, current)
				end)
				if ok then
					state.hops = state.hops + 1
					state.lastHopReason = reason or "manual"
					state.lastHopAt = Core.now()
					state.lastHopPing = tonumber(chosen.ping)
					state.hopBlockedUntil = state.lastHopAt + cooldown
					state.lastError = nil
					state.leaveRequested = false
					AfkLoop.rememberServer(chosen.id, {
						reason = state.lastHopReason,
						ping = chosen.ping,
						playing = chosen.playing,
						capacity = chosen.maxPlayers,
					})
					return true
				end
			end
		end

		-- Fallback: rejoin the same place on a fresh server.
		if limiterFallbackTeleport() then
			local ok = pcall(function()
				TeleportService:Teleport(game.PlaceId, current)
			end)
			if ok then
				state.hops = state.hops + 1
				state.lastHopReason = (reason or "manual") .. " (fallback)"
				state.lastHopAt = Core.now()
				state.hopBlockedUntil = state.lastHopAt + cooldown
				state.lastError = nil
				state.leaveRequested = false
				pushServerHistory({
					id = "fallback",
					at = nowSeconds(),
					reason = state.lastHopReason,
				})
				return true
			end
		end
		state.lastError = "hop failed"
		return false
	end

	------------------------------------------------------------------
	-- Main update
	------------------------------------------------------------------

	local function handleLeaveIfMorePlayers(settingsNow)
		if settingsNow.LeaveIfMorePlayers ~= true then
			state.leaveRequested = false
			return false
		end
		if otherPlayerCount() <= 0 then
			state.leaveRequested = false
			return false
		end
		if not limiterLeave() then
			return false
		end
		local root = interfaceRoot()
		local clicked = clickFirstVisible(root, { "Leave", "Exit", "Back to Lobby", "Return to Lobby" })
		if clicked then
			state.leaveRequested = true
			return true
		end
		state.leaveRequested = true
		return false
	end

	AfkLoop.update = function(dt)
		local settingsNow = settings()
		local master = settingsNow.AfkLoop == true

		-- The prompt bypass is safe even while paused by the stealth
		-- module; everything else waits until the pause is over.
		if settingsNow.AutoStillPlaying == true then
			pcall(AfkLoop.handleStillPlaying)
		end
		if settingsNow.IdleNudge == true then
			pcall(AfkLoop.nudgeIdle, false)
		end

		-- A stealth alert or another module may ask for a hop. Handle it
		-- before the pause and lobby gates, otherwise a paused loop could
		-- never act on the request.
		if Ctx.state.requestServerHop == true then
			Ctx.state.requestServerHop = false
			pcall(AfkLoop.hop, "requested")
		end

		if isPaused() then
			state.paused = true
			return
		end
		state.paused = false

		if settingsNow.AntiStuck == true then
			pcall(AfkLoop.antiStuck)
		end

		local wantNext = settingsNow.AutoNextStage == true or master
		if wantNext then
			pcall(AfkLoop.continueRewards)
		end

		local wantDrops = settingsNow.AutoCollectDrops == true or master
		if wantDrops then
			pcall(AfkLoop.collectDrops)
		end

		local wantRejoin = settingsNow.AutoRejoin == true or master
		if wantRejoin then
			pcall(AfkLoop.handleRejoin)
		end

		local lobby = inLobby()
		state.inLobby = lobby
		if not lobby then
			return
		end

		local wantJoin = settingsNow.AutoJoinLobby == true or master
		if wantJoin then
			pcall(AfkLoop.joinLobby)
		end

		local wantHop = settingsNow.AutoServerHop == true or master
		if wantHop and limiterHopTrigger() then
			local reason = AfkLoop.hopReason(settingsNow)
			if reason then
				pcall(AfkLoop.hop, reason)
			end
		end

		pcall(handleLeaveIfMorePlayers, settingsNow)
	end

	return AfkLoop
end
