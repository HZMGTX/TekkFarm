--[[
	AOTR Suite :: Admin
	Owner locked control panel and command console.

	The panel belongs to one Roblox account. The first account that claims
	the lock writes its user id into AOTRSuite/owner.json. From then on only
	a local player with the same user id counts as the owner. Every action
	checks the owner again, and the interface only creates the Admin tab
	for the owner. Releasing the lock deletes the owner file so the owner
	can claim again on another account.
]]

return function(Ctx)
	local Util = Ctx.Util
	local Core = Ctx.Core
	local Admin = {}

	local OWNER_FILE = "AOTRSuite/owner.json"
	local PIN_FILE = "AOTRSuite/owner.pin"

	-- Pin the Admin panel to one or more Roblox accounts on every copy of the
	-- script by putting their user ids here (comma separated). When this list
	-- is not empty it overrides the AdminPinnedOwnerId setting and
	-- AOTRSuite/owner.pin, so a saved profile cannot remove the hard pin.
	-- Leave it empty to use the setting, owner.pin, or the owner.json claim.
	local PINNED_OWNER_IDS = "11106557187, 9268499163"

	local state = {
		lastOutput = "",
		history = {},
		historyLimit = 30,
		spectating = nil,
		spectatingSubject = nil,
		previousCameraSubject = nil,
	}
	Admin.OWNER_FILE = OWNER_FILE
	Admin.PIN_FILE = PIN_FILE
	Admin.PINNED_OWNER_IDS = PINNED_OWNER_IDS

	local stopSpectateNow = nil

	------------------------------------------------------------------
	-- Helpers
	------------------------------------------------------------------

	local function now()
		local ok, value = pcall(Util.now)
		if ok and tonumber(value) then
			return tonumber(value)
		end
		return os.clock()
	end

	local function wallTime()
		local ok, value = pcall(function()
			return os.time()
		end)
		if ok and tonumber(value) then
			return math.floor(tonumber(value))
		end
		return math.floor(now())
	end

	local function trim(text)
		return (tostring(text or ""):match("^%s*(.-)%s*$"))
	end

	local function settingsNow()
		local ok, cfg = pcall(function()
			return Ctx.Config.Get()
		end)
		if ok and type(cfg) == "table" then
			return cfg
		end
		return {}
	end

	local function log(level, message)
		local diagnostics = Ctx.Diagnostics
		if diagnostics and type(diagnostics.log) == "function" then
			pcall(diagnostics.log, level, message)
		end
	end

	local function hasFileIO()
		return type(writefile) == "function" and type(readfile) == "function"
	end

	local function ensureFolder(path)
		if type(makefolder) ~= "function" then
			return
		end
		local current = ""
		for segment in string.gmatch(path, "[^/\\]+") do
			current = current .. "/" .. segment
			pcall(makefolder, current)
		end
	end

	local function addPinnedId(list, seen, value)
		local text = tostring(value or "")
		for digits in string.gmatch(text, "%d+") do
			local id = tonumber(digits)
			if id ~= nil and id == id and id > 0 and id ~= math.huge then
				id = math.floor(id)
				if not seen[id] then
					seen[id] = true
					table.insert(list, id)
				end
			end
		end
	end

	local function parseJsonPinnedIds(text, list, seen)
		for _, key in ipairs({ "pinnedOwnerIds", "pinnedOwnerId", "ownerUserIds", "ownerIds", "userId" }) do
			local arrayBody = string.match(text, '"' .. key .. '"%s*:%s*%[([^%]]*)%]')
			if arrayBody ~= nil then
				for digits in string.gmatch(arrayBody, "%d+") do
					addPinnedId(list, seen, digits)
				end
				return true
			end
			local single = string.match(text, '"' .. key .. '"%s*:%s*"?(%d+)"?')
			if single ~= nil then
				addPinnedId(list, seen, single)
				return true
			end
		end
		return false
	end

	local function parsePinnedIds(value)
		local list = {}
		local seen = {}
		if type(value) == "number" then
			addPinnedId(list, seen, tostring(value))
		elseif type(value) == "table" then
			for _, item in ipairs(value) do
				if type(item) == "number" or type(item) == "string" then
					addPinnedId(list, seen, item)
				end
			end
		elseif type(value) == "string" then
			local trimmed = string.match(value, "^%s*(.-)%s*$") or ""
			if trimmed ~= "" then
				if trimmed:find('[%c{}%[%]"\']') then
					parseJsonPinnedIds(trimmed, list, seen)
				else
					local valid = true
					for token in string.gmatch(trimmed, "[^,%s;]+") do
						if token:match("^%d+$") then
							addPinnedId(list, seen, token)
						else
							valid = false
						end
					end
					if not valid then
						return {}
					end
				end
			end
		end
		return list
	end

	local function pinnedOwnerIds()
		local constantIds = parsePinnedIds(Admin.PINNED_OWNER_IDS)
		if #constantIds > 0 then
			return constantIds
		end
		-- A profile setting (saved in the config file) can pin the lock
		-- to one or more accounts before any account claims it.
		local settingIds = parsePinnedIds(settingsNow().AdminPinnedOwnerId)
		if #settingIds > 0 then
			return settingIds
		end
		if hasFileIO() then
			local ok, raw = pcall(readfile, PIN_FILE)
			if ok and type(raw) == "string" then
				local fileIds = parsePinnedIds(raw)
				if #fileIds > 0 then
					return fileIds
				end
			end
		end
		return {}
	end

	local function localPlayer()
		local ok, player = pcall(function()
			return game:GetService("Players").LocalPlayer
		end)
		if ok then
			return player
		end
		return nil
	end

	local function localRoot()
		local player = localPlayer()
		if not player then
			return nil
		end
		local ok, root = pcall(function()
			local character = player.Character
			if not character then
				return nil
			end
			return character:FindFirstChild("HumanoidRootPart")
		end)
		if ok then
			return root
		end
		return nil
	end

	-- Position of a part. The CFrame value is preferred because a frame
	-- write is what teleports use; the plain Position field is the fallback.
	local function partPosition(part)
		if not part then
			return nil
		end
		local position = nil
		pcall(function()
			local cframe = part.CFrame
			if cframe and cframe.Position then
				position = cframe.Position
			end
		end)
		if position == nil then
			pcall(function()
				position = part.Position
			end)
		end
		return position
	end

	local function getPlayersList()
		local player = localPlayer()
		local ok, list = pcall(function()
			return game:GetService("Players"):GetPlayers()
		end)
		if ok and type(list) == "table" then
			return list
		end
		return player and { player } or {}
	end

	local function finiteNumber(value)
		local number = tonumber(value)
		if number == nil or number ~= number then
			return nil
		end
		if number == math.huge or number == -math.huge then
			return nil
		end
		return number
	end

	------------------------------------------------------------------
	-- Owner lock
	------------------------------------------------------------------

	local function sanitizeOwnerName(name)
		local text = tostring(name or "Owner"):gsub('[%c"\\]', "")
		if #text > 48 then
			text = text:sub(1, 48)
		end
		if text == "" then
			text = "Owner"
		end
		return text
	end

	local function parseOwner(raw)
		if type(raw) ~= "string" or raw == "" then
			return nil
		end
		local decoded = Util.jsonDecode(raw)
		if type(decoded) == "table" and tonumber(decoded.userId) ~= nil then
			local id = tonumber(decoded.userId)
			if id and id > 0 then
				return {
					userId = id,
					name = tostring(decoded.name or "Owner"),
					claimedAt = tonumber(decoded.claimedAt) or 0,
				}
			end
		end
		-- Some executors expose no HttpService JSON. The owner file is
		-- simple enough to read with patterns in that case.
		local id = tonumber(string.match(raw, '"userId"%s*:%s*(%-?%d+)'))
		if id == nil or id <= 0 then
			return nil
		end
		local name = string.match(raw, '"name"%s*:%s*"([^"]*)"') or "Owner"
		local claimedAt = tonumber(string.match(raw, '"claimedAt"%s*:%s*(%-?%d+)')) or 0
		return { userId = id, name = name, claimedAt = claimedAt }
	end

	local function readOwner()
		if not hasFileIO() then
			return nil
		end
		local ok, raw = pcall(readfile, OWNER_FILE)
		if not ok or type(raw) ~= "string" or raw == "" then
			return nil
		end
		return parseOwner(raw)
	end

	local function writeOwner(owner)
		if not hasFileIO() or type(owner) ~= "table" then
			return false
		end
		local userId = tonumber(owner.userId) or 0
		if userId <= 0 then
			return false
		end
		local name = sanitizeOwnerName(owner.name)
		local claimedAt = math.floor(tonumber(owner.claimedAt) or now())
		local content = string.format('{"userId":%d,"name":"%s","claimedAt":%d}', userId, name, claimedAt)
		ensureFolder("AOTRSuite")
		local tempPath = OWNER_FILE .. ".tmp"
		pcall(writefile, tempPath, content)
		pcall(writefile, OWNER_FILE, content)
		if type(delfile) == "function" then
			pcall(delfile, tempPath)
		end
		local okVerify, verifyRaw = pcall(readfile, OWNER_FILE)
		return okVerify and verifyRaw == content
	end

	Admin.status = function()
		local player = localPlayer()
		local userId = nil
		local playerName = nil
		if player then
			local okId, rawId = pcall(function()
				return player.UserId
			end)
			userId = okId and tonumber(rawId) or nil
			local okName, rawName = pcall(function()
				return player.Name
			end)
			playerName = okName and tostring(rawName or "?") or nil
		end
		local pinnedIds = pinnedOwnerIds()
		if #pinnedIds > 0 then
			local isOwner = false
			if player ~= nil and userId ~= nil and userId > 0 then
				for _, pinnedId in ipairs(pinnedIds) do
					if userId == pinnedId then
						isOwner = true
						break
					end
				end
			end
			local reason = "owner"
			if player == nil then
				reason = "the local player is not available"
			elseif userId == nil or userId <= 0 then
				reason = "the local account has no user id"
			elseif not isOwner then
				reason = "the owner lock belongs to another account"
			end
			return {
				available = true,
				claimed = true,
				pinned = true,
				pinnedIds = pinnedIds,
				isOwner = isOwner,
				ownerUserId = isOwner and userId or pinnedIds[1],
				ownerName = isOwner and (playerName or "Owner") or "Pinned owner",
				localUserId = userId,
				localName = playerName,
				reason = reason,
			}
		end
		local owner = readOwner()
		local ownerUserId = owner and tonumber(owner.userId) or nil
		local isOwner = owner ~= nil and userId ~= nil and userId > 0 and userId == ownerUserId
		local status = {
			available = hasFileIO(),
			claimed = owner ~= nil,
			isOwner = isOwner,
			ownerUserId = ownerUserId,
			ownerName = owner and owner.name or nil,
			localUserId = userId,
			localName = playerName,
			reason = "owner",
		}
		if not status.available then
			status.reason = "this executor has no file access, so the owner lock cannot be stored"
		elseif not status.claimed then
			status.reason = "no owner is claimed yet"
		elseif player == nil then
			status.reason = "the local player is not available"
		elseif userId == nil or userId <= 0 then
			status.reason = "the local account has no user id"
		elseif not isOwner then
			status.reason = "the owner lock belongs to another account"
		end
		return status
	end

	Admin.isOwner = function()
		return Admin.status().isOwner == true
	end

	local function requireOwner()
		local status = Admin.status()
		if status.isOwner then
			return true
		end
		state.lastDenied = { at = now(), reason = status.reason }
		return false, status.reason or "owner only"
	end

	Admin.claim = function()
		if #pinnedOwnerIds() > 0 then
			if Admin.status().isOwner then
				return true, "this account is the pinned owner"
			end
			return false, "the owner lock is pinned to another account"
		end
		if not hasFileIO() then
			return false, "this executor has no file access, the owner lock cannot be stored"
		end
		if readOwner() ~= nil then
			local status = Admin.status()
			if status.isOwner then
				return true, "this account is already the owner"
			end
			return false, "the owner lock is already claimed by another account"
		end
		local player = localPlayer()
		if not player then
			return false, "the local player is not available"
		end
		local okId, rawId = pcall(function()
			return player.UserId
		end)
		local userId = okId and tonumber(rawId) or nil
		if userId == nil or userId <= 0 then
			return false, "the account has no valid user id"
		end
		local okName, rawName = pcall(function()
			return player.Name
		end)
		local name = sanitizeOwnerName(okName and rawName or "Owner")
		if not writeOwner({ userId = userId, name = name, claimedAt = wallTime() }) then
			return false, "the owner file could not be written"
		end
		log("INFO", "owner lock claimed by " .. name .. " (" .. tostring(userId) .. ")")
		return true, "owner claimed by " .. name .. " (" .. tostring(userId) .. ")"
	end

	Admin.release = function(confirm)
		if confirm ~= true then
			return false, "confirmation required"
		end
		local allowed, reason = requireOwner()
		if not allowed then
			return false, "owner only: " .. tostring(reason)
		end
		if #pinnedOwnerIds() > 0 then
			return false, "the owner lock is pinned and cannot be released"
		end
		local previous = readOwner()
		-- Hand over cleanly: restore the camera, stop the spy and drop the
		-- session history so the next owner starts from a clean panel.
		if stopSpectateNow then
			stopSpectateNow()
		end
		local spy = Ctx.RemoteSpy
		if spy and type(spy.clear) == "function" then
			pcall(spy.clear)
		end
		pcall(function()
			Ctx.Config.Set("AdminRemoteSpy", false)
			Ctx.Config.Save()
		end)
		state.history = {}
		state.lastOutput = ""
		if type(delfile) == "function" then
			pcall(delfile, OWNER_FILE)
		elseif hasFileIO() then
			pcall(writefile, OWNER_FILE, "")
		end
		if readOwner() ~= nil then
			return false, "the owner file could not be removed"
		end
		log("INFO", "owner lock released by " .. tostring(previous and previous.name or "owner"))
		return true, "owner lock released"
	end

	------------------------------------------------------------------
	-- Server info
	------------------------------------------------------------------

	local function buildServerInfo()
		local info = {
			jobId = "",
			placeId = 0,
			gameId = 0,
			playerCount = 0,
			maxPlayers = 0,
			uptimeSeconds = 0,
			uptime = "00:00",
			ping = nil,
			executor = "unknown",
			profile = "default",
			interfaceName = "none",
			version = Core and Core.VERSION or "?",
			ownerName = nil,
			ownerUserId = nil,
			isOwner = false,
		}
		pcall(function()
			info.jobId = tostring(game.JobId or "")
			info.placeId = tonumber(game.PlaceId) or 0
			info.gameId = tonumber(game.GameId) or 0
		end)
		local okCount, count = pcall(function()
			return #game:GetService("Players"):GetPlayers()
		end)
		if okCount and tonumber(count) then
			info.playerCount = tonumber(count)
		end
		local okMax, maxPlayers = pcall(function()
			return game:GetService("Players").MaxPlayers
		end)
		if okMax and tonumber(maxPlayers) then
			info.maxPlayers = tonumber(maxPlayers)
		end
		local diagnostics = Ctx.Diagnostics
		if diagnostics and type(diagnostics.state) == "table" then
			local startedAt = tonumber(diagnostics.state.startedAt)
			if startedAt then
				info.uptimeSeconds = math.max(0, now() - startedAt)
			end
			info.uptime = Util.formatDuration(info.uptimeSeconds)
			info.executor = tostring(diagnostics.state.executor or "unknown")
			if info.executor == "" then
				info.executor = "unknown"
			end
			info.profile = tostring(diagnostics.state.profile or "default")
			info.interfaceName = tostring(diagnostics.state.interface or "none")
		end
		local afk = Ctx.AfkLoop
		if afk and type(afk.currentPing) == "function" then
			local okPing, pingValue = pcall(afk.currentPing)
			if okPing then
				info.ping = tonumber(pingValue)
			end
		end
		local status = Admin.status()
		info.ownerName = status.ownerName
		info.ownerUserId = status.ownerUserId
		info.isOwner = status.isOwner == true
		return info
	end

	Admin.serverInfo = function()
		local allowed, reason = requireOwner()
		if not allowed then
			return nil, reason
		end
		return buildServerInfo()
	end

	local function summariseServer(info)
		local pingText = info.ping and string.format("%.0f ms", info.ping) or "n/a"
		local playersText = tostring(info.playerCount)
		if info.maxPlayers and info.maxPlayers > 0 then
			playersText = playersText .. "/" .. tostring(info.maxPlayers)
		end
		local lines = {
			"Job ID: " .. tostring(info.jobId ~= "" and info.jobId or "n/a"),
			string.format("Place ID: %d | Game ID: %d", tonumber(info.placeId) or 0, tonumber(info.gameId) or 0),
			string.format("Players: %s | Ping: %s | Uptime: %s", playersText, pingText, tostring(info.uptime)),
			string.format(
				"Executor: %s | Interface: %s | Profile: %s | Version: %s",
				tostring(info.executor),
				tostring(info.interfaceName),
				tostring(info.profile),
				tostring(info.version)
			),
			string.format("Owner: %s (ID %s)", tostring(info.ownerName or "-"), tostring(info.ownerUserId or "-")),
		}
		return table.concat(lines, "\n")
	end

	Admin.serverSummary = function()
		local allowed, reason = requireOwner()
		if not allowed then
			return "Owner lock: " .. tostring(reason)
		end
		return summariseServer(buildServerInfo())
	end

	------------------------------------------------------------------
	-- Players
	------------------------------------------------------------------

	local function playerEntry(player, localP, localPos)
		local entry = {
			name = "?",
			displayName = "?",
			userId = 0,
			health = nil,
			maxHealth = nil,
			distance = nil,
			isLocal = player == localP,
		}
		pcall(function()
			entry.name = tostring(player.Name or "?")
			entry.displayName = tostring(player.DisplayName or player.Name or "?")
		end)
		pcall(function()
			entry.userId = tonumber(player.UserId) or 0
		end)
		local character = nil
		pcall(function()
			character = player.Character
		end)
		if character then
			local humanoid = nil
			local root = nil
			pcall(function()
				humanoid = character:FindFirstChildOfClass("Humanoid")
				root = character:FindFirstChild("HumanoidRootPart")
			end)
			if humanoid then
				pcall(function()
					entry.health = tonumber(humanoid.Health)
					entry.maxHealth = tonumber(humanoid.MaxHealth)
				end)
			end
			if root and localPos then
				pcall(function()
					entry.distance = Core.vec.distance(localPos, root.Position)
				end)
			end
		end
		return entry
	end

	local function localSnapshot()
		local localP = localPlayer()
		local localPos = partPosition(localRoot())
		return localP, localPos
	end

	local function currentEntries()
		local localP, localPos = localSnapshot()
		local entries = {}
		for _, player in ipairs(getPlayersList()) do
			table.insert(entries, playerEntry(player, localP, localPos))
		end
		return entries
	end

	local function sortEntries(entries)
		table.sort(entries, function(a, b)
			if a.isLocal ~= b.isLocal then
				return a.isLocal == true
			end
			local da = a.distance or 1e12
			local db = b.distance or 1e12
			if da ~= db then
				return da < db
			end
			return a.name < b.name
		end)
	end

	local function matchPlayer(query)
		local wanted = string.lower(trim(query))
		if wanted == "" then
			return nil, nil
		end
		local localP, localPos = localSnapshot()
		local bestPlayer, bestEntry, bestScore = nil, nil, 0
		for _, player in ipairs(getPlayersList()) do
			local entry = playerEntry(player, localP, localPos)
			local name = string.lower(entry.name)
			local display = string.lower(entry.displayName)
			local idText = tostring(entry.userId)
			local score = 0
			if name == wanted or display == wanted or idText == wanted then
				score = 3
			elseif string.sub(name, 1, #wanted) == wanted or string.sub(display, 1, #wanted) == wanted then
				score = 2
			elseif string.find(name, wanted, 1, true) or string.find(display, wanted, 1, true) then
				score = 1
			end
			if score > bestScore then
				bestScore = score
				bestPlayer = player
				bestEntry = entry
			end
		end
		return bestPlayer, bestEntry
	end

	Admin.listPlayers = function()
		local allowed, reason = requireOwner()
		if not allowed then
			return {}, "owner lock: " .. tostring(reason)
		end
		local entries = currentEntries()
		sortEntries(entries)
		return entries
	end

	Admin.playersSummary = function(limit)
		local allowed, reason = requireOwner()
		if not allowed then
			return "Owner lock: " .. tostring(reason)
		end
		local entries = currentEntries()
		sortEntries(entries)
		local shown = math.min(#entries, math.max(1, math.floor(tonumber(limit) or 12)))
		local lines = {}
		for index = 1, shown do
			local entry = entries[index]
			local parts = { tostring(entry.name) }
			if entry.displayName ~= entry.name and entry.displayName ~= "?" then
				table.insert(parts, "(" .. tostring(entry.displayName) .. ")")
			end
			if entry.userId and entry.userId > 0 then
				table.insert(parts, "id " .. tostring(entry.userId))
			end
			if entry.health then
				table.insert(parts, string.format("%d/%d HP", math.floor(entry.health), math.floor(entry.maxHealth or entry.health)))
			end
			if entry.distance then
				table.insert(parts, string.format("%.0f studs", entry.distance))
			end
			if entry.isLocal then
				table.insert(parts, "[you]")
			end
			table.insert(lines, table.concat(parts, " | "))
		end
		if #lines == 0 then
			return "No players found."
		end
		if #entries > shown then
			table.insert(lines, string.format("... and %d more", #entries - shown))
		end
		return table.concat(lines, "\n")
	end

	------------------------------------------------------------------
	-- Teleport and spectate
	------------------------------------------------------------------

	Admin.teleportTo = function(x, y, z)
		local allowed, reason = requireOwner()
		if not allowed then
			return false, "owner only: " .. tostring(reason)
		end
		x, y, z = finiteNumber(x), finiteNumber(y), finiteNumber(z)
		if x == nil or y == nil or z == nil then
			return false, "coordinates must be three numbers"
		end
		local root = localRoot()
		if not root then
			return false, "the character is not ready"
		end
		local ok = pcall(function()
			root.CFrame = CFrame.new(Vector3.new(x, y, z))
		end)
		if not ok then
			return false, "the teleport failed"
		end
		return true, string.format("teleported to (%.1f, %.1f, %.1f)", x, y, z)
	end

	Admin.teleportToPlayer = function(query)
		local allowed, reason = requireOwner()
		if not allowed then
			return false, "owner only: " .. tostring(reason)
		end
		local target, entry = matchPlayer(query)
		if not target then
			return false, "player not found: " .. tostring(query)
		end
		local targetRoot = nil
		pcall(function()
			local character = target.Character
			targetRoot = character and character:FindFirstChild("HumanoidRootPart")
		end)
		local targetPos = partPosition(targetRoot)
		if targetPos == nil then
			return false, "the target has no position yet"
		end
		local root = localRoot()
		if not root then
			return false, "the character is not ready"
		end
		local offset = Core.number(settingsNow().AdminTeleportOffset, 4, 0, 30)
		local base = Vector3.new(targetPos.X or 0, targetPos.Y or 0, targetPos.Z or 0)
		local direction = Vector3.new(0, 0, 1)
		local localPos = partPosition(root)
		if localPos then
			local away = Core.vec.flat(Core.vec.sub(localPos, base))
			if Core.vec.magnitude(away) > 0.5 then
				direction = Core.vec.unit(away)
			end
		end
		local destination = Core.vec.add(base, Core.vec.scale(direction, offset))
		local okSet = pcall(function()
			root.CFrame = CFrame.new(destination)
		end)
		if not okSet then
			return false, "the teleport failed"
		end
		return true, string.format("teleported to %s (offset %.0f)", tostring(entry and entry.name or query), offset)
	end

	stopSpectateNow = function()
		local name = state.spectating and state.spectating.name or nil
		local hadTarget = state.spectating ~= nil
		state.spectating = nil
		state.spectatingSubject = nil
		local previous = state.previousCameraSubject
		state.previousCameraSubject = nil
		pcall(function()
			local camera = workspace.CurrentCamera
			if camera then
				camera.CameraSubject = previous
			end
		end)
		if hadTarget then
			return true, "stopped spectating " .. tostring(name or "player")
		end
		return false, "not spectating"
	end

	local function resolveSubject(player)
		local subject = nil
		pcall(function()
			local character = player and player.Character
			if character then
				subject = character:FindFirstChildOfClass("Humanoid") or character:FindFirstChild("HumanoidRootPart")
			end
		end)
		return subject
	end

	Admin.spectate = function(query)
		local allowed, reason = requireOwner()
		if not allowed then
			return false, "owner only: " .. tostring(reason)
		end
		local target, entry = matchPlayer(query)
		if not target then
			return false, "player not found: " .. tostring(query)
		end
		local subject = resolveSubject(target)
		if not subject then
			return false, "the target has no character"
		end
		local camera = nil
		pcall(function()
			camera = workspace.CurrentCamera
		end)
		if not camera then
			return false, "no camera is available"
		end
		if state.spectating == nil then
			local okPrevious, previous = pcall(function()
				return camera.CameraSubject
			end)
			state.previousCameraSubject = okPrevious and previous or nil
		end
		local okSet = pcall(function()
			camera.CameraSubject = subject
		end)
		if not okSet then
			return false, "the camera could not be changed"
		end
		state.spectating = {
			userId = entry and entry.userId or 0,
			name = entry and entry.name or tostring(target.Name or "?"),
		}
		state.spectatingSubject = subject
		return true, "spectating " .. tostring(state.spectating.name)
	end

	Admin.stopSpectate = function()
		local allowed, reason = requireOwner()
		if not allowed then
			return false, "owner only: " .. tostring(reason)
		end
		return stopSpectateNow()
	end

	Admin.spectating = function()
		if not Admin.isOwner() then
			return nil
		end
		return state.spectating
	end

	Admin.update = function()
		if state.spectating == nil then
			return
		end
		local wanted = tonumber(state.spectating.userId) or 0
		local target = nil
		for _, player in ipairs(getPlayersList()) do
			local okId, id = pcall(function()
				return tonumber(player.UserId)
			end)
			if okId and id == wanted and wanted ~= 0 then
				target = player
				break
			end
		end
		if target == nil then
			stopSpectateNow()
			return
		end
		-- Follow the target across respawns: point the camera at the new
		-- humanoid instead of the destroyed one.
		local subject = resolveSubject(target)
		if subject ~= nil and subject ~= state.spectatingSubject then
			local okSet = pcall(function()
				local camera = workspace.CurrentCamera
				if camera then
					camera.CameraSubject = subject
				end
			end)
			if okSet then
				state.spectatingSubject = subject
			end
		end
	end

	------------------------------------------------------------------
	-- Master automation switch
	------------------------------------------------------------------

	local AUTOMATION_TOGGLES = {
		"AutoFarm",
		"AutoReload",
		"AutoRefill",
		"AutoUseSkills",
		"AutoCrit",
		"AutoDodge",
		"AntiRagdoll",
		"FallProtection",
		"AutoBladeSwap",
		"AutoStart",
		"Kaitun",
		"AutoNextStage",
		"AutoStillPlaying",
		"AutoCollectDrops",
		"AntiStuck",
		"AfkLoop",
		"AutoJoinLobby",
		"AutoServerHop",
		"AutoRejoin",
		"ClaimAchievements",
		"ClaimQuests",
		"ClaimBattlePass",
		"AutoQuests",
		"AutoEventRewards",
		"AutoPromoCodes",
		"AutoOpenChests",
		"WavesRollBlessing",
		"WavesBuyUpgrades",
		"WavesAutoUpgrade",
		"WavesAutoSkip",
		"WavesGetCrates",
		"ShifterAuto",
		"AutoStatDistribute",
		"AutoAwakening",
		"AutoResonance",
		"MasteryFarm",
		"ShifterBurstOnAwaken",
		"ShifterGaugePredict",
		"CombatCombo",
		"LungeDodge",
		"AutoParry",
		"LowHpRetreat",
		"RaidSolver",
		"RaidDodge",
		"RaidEvac",
		"RaidWeakPointFirst",
		"RaidMinionClear",
		"RaidEnrageGuard",
		"RaidPhaseAlerts",
		"RaidSupplyMemory",
		"AutoRoll",
		"AutoSalvage",
		"AutoCraft",
		"AutoUpgradeGear",
		"AutoEquipBest",
		"BuyBoosts",
		"AutoPotato",
	}

	-- Self harming options stay off even when everything is enabled.
	local AUTOMATION_ALWAYS_OFF = {
		"AutoWaveDie",
		"StreakDie",
		"LeaveIfMorePlayers",
	}

	Admin.setAutomation = function(enabled)
		local allowed, reason = requireOwner()
		if not allowed then
			return false, "owner only: " .. tostring(reason)
		end
		local value = enabled == true
		local defaults = Ctx.Config.DEFAULTS
		for _, key in ipairs(AUTOMATION_TOGGLES) do
			if defaults[key] ~= nil then
				Ctx.Config.Set(key, value)
			end
		end
		for _, key in ipairs(AUTOMATION_ALWAYS_OFF) do
			if defaults[key] ~= nil then
				Ctx.Config.Set(key, false)
			end
		end
		pcall(Ctx.Config.Save)
		pcall(function()
			if Ctx.Hub and type(Ctx.Hub.refresh) == "function" then
				Ctx.Hub.refresh()
			end
		end)
		return true, value and "all automation enabled" or "all automation disabled"
	end

	------------------------------------------------------------------
	-- Console helpers
	------------------------------------------------------------------

	local function copyText(text)
		if text == nil then
			return false
		end
		local payload = tostring(text)
		local copied = false
		if type(setclipboard) == "function" then
			copied = pcall(setclipboard, payload)
		end
		if not copied and type(setrbxclipboard) == "function" then
			copied = pcall(setrbxclipboard, payload)
		end
		return copied == true
	end

	Admin.copy = copyText

	Admin.helpText = function()
		return table.concat({
			"Admin console commands (owner only):",
			"help - this list",
			"owner - owner lock status",
			"info - server and suite info",
			"players - online player list",
			"coords - your position",
			"tp <x> <y> <z> - teleport your character",
			"tpto <player> - teleport next to a player",
			"spectate <player> / unspectate - watch a player",
			"beacon <x> <y> <z> | beacon off - world marker",
			"farm on|off - toggle auto farm",
			"esp on|off - toggle titan ESP",
			"spy on|off|clear|export|status - remote spy",
			"everything on|off - master automation switch",
			"set <Setting> <value> - change any config setting",
			"config [name] - show or switch config profile",
			"save / reload - save or reload config",
			"export - export diagnostics report",
			"ui - rebuild the interface",
			"hop confirm - server hop",
			"rejoin confirm - rejoin this server",
			"panic confirm - stop the suite and clean up",
			"release confirm - release the owner lock",
		}, "\n")
	end

	Admin.history = function()
		if not Admin.isOwner() then
			return {}
		end
		local out = {}
		for index, entry in ipairs(state.history) do
			out[index] = {
				at = entry.at,
				command = entry.command,
				ok = entry.ok,
				output = entry.output,
			}
		end
		return out
	end

	Admin.lastOutput = function()
		if not Admin.isOwner() then
			return ""
		end
		return state.lastOutput
	end

	local function parseOnOff(text)
		local lowered = string.lower(trim(text))
		if lowered == "on" or lowered == "true" or lowered == "1" then
			return true
		elseif lowered == "off" or lowered == "false" or lowered == "0" then
			return false
		end
		return nil
	end

	local function parseCoords(text)
		local x, y, z = string.match(tostring(text or ""), "^%s*([%-%d%.]+)[%s,]+([%-%d%.]+)[%s,]+([%-%d%.]+)%s*$")
		x, y, z = finiteNumber(x), finiteNumber(y), finiteNumber(z)
		if x == nil or y == nil or z == nil then
			return nil
		end
		return x, y, z
	end

	local function applySetting(key, valueText)
		local defaults = Ctx.Config.DEFAULTS
		if type(defaults) ~= "table" or defaults[key] == nil then
			return false, "unknown setting: " .. tostring(key)
		end
		if key == "ConfigProfile" or key == "ConfigSchema" then
			return false, "this setting is read only"
		end
		local default = defaults[key]
		local kind = type(default)
		local value = nil
		if kind == "boolean" then
			value = parseOnOff(valueText)
			if value == nil then
				return false, "expected true or false"
			end
		elseif kind == "number" then
			value = finiteNumber(trim(valueText))
			if value == nil then
				return false, "expected a number"
			end
		elseif kind == "string" then
			value = tostring(valueText or "")
		elseif kind == "table" then
			local raw = trim(valueText)
			if raw == "" then
				value = {}
			elseif string.sub(raw, 1, 1) == "[" or string.sub(raw, 1, 1) == "{" then
				local decoded = Util.jsonDecode(raw)
				if type(decoded) ~= "table" then
					return false, "expected a JSON list or object"
				end
				value = decoded
			else
				local list = {}
				for piece in string.gmatch(raw, "([^,]+)") do
					local item = trim(piece)
					if item ~= "" then
						table.insert(list, item)
					end
				end
				value = list
			end
		else
			return false, "unsupported setting type"
		end
		Ctx.Config.Set(key, value)
		local shown = "table"
		if type(value) ~= "table" then
			shown = tostring(value)
		else
			shown = Util.jsonEncode(value) or "table"
		end
		return true, string.format("set %s = %s", key, shown)
	end

	local RISKY_COMMANDS = {
		hop = true,
		rejoin = true,
		panic = true,
		release = true,
	}

	local function dispatch(command, rest)
		if command == "help" then
			return true, Admin.helpText()
		elseif command == "owner" then
			local status = Admin.status()
			return true,
				table.concat({
					"claimed: " .. tostring(status.claimed == true),
					"is owner: " .. tostring(status.isOwner == true),
					string.format("owner: %s (ID %s)", tostring(status.ownerName or "-"), tostring(status.ownerUserId or "-")),
					string.format("this account: %s (ID %s)", tostring(status.localName or "-"), tostring(status.localUserId or "-")),
					"reason: " .. tostring(status.reason or ""),
				}, "\n")
		elseif command == "info" then
			return true, Admin.serverSummary()
		elseif command == "players" then
			return true, Admin.playersSummary(20)
		elseif command == "coords" then
			local root = localRoot()
			if not root then
				return false, "the character is not ready"
			end
			local pos = partPosition(root)
			if not pos then
				return false, "the position could not be read"
			end
			return true, string.format("(%.1f, %.1f, %.1f)", pos.X or 0, pos.Y or 0, pos.Z or 0)
		elseif command == "tp" or command == "teleport" then
			local x, y, z = parseCoords(rest)
			if x == nil then
				return false, "usage: tp <x> <y> <z>"
			end
			return Admin.teleportTo(x, y, z)
		elseif command == "tpto" then
			if trim(rest) == "" then
				return false, "usage: tpto <player>"
			end
			return Admin.teleportToPlayer(rest)
		elseif command == "spectate" then
			if trim(rest) == "" then
				return false, "usage: spectate <player>"
			end
			return Admin.spectate(rest)
		elseif command == "unspectate" then
			return Admin.stopSpectate()
		elseif command == "beacon" then
			local visuals = Ctx.Visuals
			if not visuals or type(visuals.setBeacon) ~= "function" then
				return false, "the visuals module is not available"
			end
			local lowered = string.lower(trim(rest))
			if lowered == "off" or lowered == "clear" then
				pcall(visuals.clearBeacon)
				return true, "beacon cleared"
			end
			local x, y, z = parseCoords(rest)
			if x == nil then
				return false, "usage: beacon <x> <y> <z> | beacon off"
			end
			local okSet, result = pcall(visuals.setBeacon, { x = x, y = y, z = z })
			if okSet and result ~= false then
				return true, string.format("beacon set to (%.1f, %.1f, %.1f)", x, y, z)
			end
			return false, "the beacon could not be set"
		elseif command == "farm" or command == "esp" then
			local value = parseOnOff(rest)
			if value == nil then
				return false, "usage: " .. command .. " on|off"
			end
			local key = command == "farm" and "AutoFarm" or "TitanEsp"
			Ctx.Config.Set(key, value)
			return true, key .. " = " .. tostring(value)
		elseif command == "spy" then
			local spy = Ctx.RemoteSpy
			if not spy then
				return false, "the remote spy module is not available"
			end
			local lowered = string.lower(trim(rest))
			if lowered == "on" or lowered == "off" then
				local enabled = lowered == "on"
				if type(spy.setEnabled) == "function" then
					spy.setEnabled(enabled)
				else
					Ctx.Config.Set("AdminRemoteSpy", enabled)
				end
				return true, "remote spy " .. lowered
			elseif lowered == "clear" then
				pcall(spy.clear)
				return true, "remote spy buffer cleared"
			elseif lowered == "export" then
				local okExport, path, message = pcall(spy.export)
				if okExport and path then
					return true, "remote spy log saved: " .. tostring(path)
				end
				return false, "the remote spy log could not be exported: " .. tostring(okExport and message or path)
			elseif lowered == "" or lowered == "status" then
				if type(spy.summary) == "function" then
					return true, spy.summary(8)
				end
				return false, "the remote spy module is not available"
			end
			return false, "usage: spy on|off|clear|export|status"
		elseif command == "everything" then
			local value = parseOnOff(rest)
			if value == nil then
				return false, "usage: everything on|off"
			end
			return Admin.setAutomation(value)
		elseif command == "set" then
			local key, valueText = string.match(trim(rest), "^(%S+)%s*(.*)$")
			if key == nil or valueText == nil then
				return false, "usage: set <Setting> <value>"
			end
			return applySetting(key, valueText)
		elseif command == "config" then
			local wanted = trim(rest)
			if wanted == "" then
				return true, "active profile: " .. tostring(Ctx.Config.ActiveProfile)
			end
			local selected = Ctx.Config.Select(wanted)
			if Ctx.Hub and type(Ctx.Hub.refresh) == "function" then
				pcall(Ctx.Hub.refresh)
			end
			return true, "active profile: " .. tostring(selected)
		elseif command == "save" then
			local saved = Ctx.Config.Save()
			return saved == true, saved == true and "config saved" or "the config could not be saved"
		elseif command == "reload" then
			local loaded = Ctx.Config.loadProfile(Ctx.Config.ActiveProfile)
			if loaded and Ctx.Hub and type(Ctx.Hub.refresh) == "function" then
				pcall(Ctx.Hub.refresh)
			end
			return loaded == true, loaded == true and "config reloaded" or "no file found for this profile"
		elseif command == "export" then
			local diagnostics = Ctx.Diagnostics
			if not diagnostics or type(diagnostics.export) ~= "function" then
				return false, "the diagnostics module is not available"
			end
			local okExport, path = pcall(diagnostics.export)
			if okExport and path then
				return true, "report saved: " .. tostring(path)
			end
			return false, "the report could not be exported"
		elseif command == "ui" or command == "refresh" then
			if not Ctx.Hub or type(Ctx.Hub.build) ~= "function" then
				return false, "the interface module is not available"
			end
			local okBuild, err = pcall(Ctx.Hub.build)
			return okBuild == true, okBuild == true and "interface rebuilt" or tostring(err)
		elseif command == "hop" then
			local afk = Ctx.AfkLoop
			if not afk or type(afk.hop) ~= "function" then
				return false, "the afk loop module is not available"
			end
			local okHop, hopped = pcall(afk.hop, "admin console")
			if okHop and hopped == true then
				return true, "server hop started"
			end
			return false, "the server hop failed"
		elseif command == "rejoin" then
			local player = localPlayer()
			if not player then
				return false, "the local player is not available"
			end
			local okRejoin = pcall(function()
				local teleportService = game:GetService("TeleportService")
				teleportService:TeleportToPlaceInstance(game.PlaceId, game.JobId, player)
			end)
			if okRejoin then
				return true, "rejoin started"
			end
			return false, "rejoin is not available in this executor"
		elseif command == "panic" then
			local panic = Ctx.Panic
			if not panic or type(panic.trigger) ~= "function" then
				return false, "the panic module is not available"
			end
			local okPanic, triggered = pcall(panic.trigger)
			if okPanic and triggered == true then
				return true, "panic triggered"
			end
			return false, "the panic trigger failed"
		elseif command == "release" then
			local okRelease, released, message = pcall(Admin.release, true)
			if okRelease and released then
				if Ctx.Hub and type(Ctx.Hub.build) == "function" then
					pcall(Ctx.Hub.build)
				end
				return true, tostring(message or "owner lock released")
			end
			return false, tostring(okRelease and message or released)
		end
		return false, "unknown command: " .. tostring(command) .. ". Type help."
	end

	Admin.runCommand = function(rawText)
		local allowed, reason = requireOwner()
		if not allowed then
			return false, "owner only: " .. tostring(reason)
		end
		local text = trim(rawText)
		if text == "" then
			return false, "type a command. Type help for the list."
		end
		local command, rest = string.match(text, "^(%S+)%s*(.*)$")
		command = string.lower(command or "")
		rest = rest or ""
		local success, output
		if RISKY_COMMANDS[command] == true and settingsNow().AdminConfirmRisky ~= false and string.lower(trim(rest)) ~= "confirm" then
			success = false
			output = "risky command: type '" .. command .. " confirm' to run it"
		else
			local okCall, resultOk, resultOutput = pcall(dispatch, command, rest)
			if okCall then
				success = resultOk == true
				output = tostring(resultOutput or "")
			else
				success = false
				output = "command error: " .. tostring(resultOk)
			end
		end
		if command == "release" and success == true then
			-- A successful release drops the session; never keep it around.
			state.history = {}
			state.lastOutput = ""
		else
			state.lastOutput = output
			table.insert(state.history, {
				at = now(),
				command = text,
				ok = success,
				output = output,
			})
			while #state.history > state.historyLimit do
				table.remove(state.history, 1)
			end
		end
		pcall(function()
			if Ctx.Hub and type(Ctx.Hub.refresh) == "function" then
				Ctx.Hub.refresh()
			end
		end)
		return success, output
	end

	------------------------------------------------------------------
	-- Teardown
	------------------------------------------------------------------

	Admin.destroy = function()
		if stopSpectateNow then
			stopSpectateNow()
		end
		state.spectating = nil
		state.spectatingSubject = nil
		state.previousCameraSubject = nil
		return true
	end

	return Admin
end
