--[[
	AOTR Suite :: RemoteSpy
	Records the outgoing remote calls of the suite for the owner admin panel.

	The spy listens to Remotes.onAction and only stores entries while the
	AdminRemoteSpy setting is on. The buffer is a ring bounded by
	AdminSpyBuffer. Nothing in here sends remote calls on its own.
]]

return function(Ctx)
	local Util = Ctx.Util
	local Core = Ctx.Core
	local RemoteSpy = {}

	local DEFAULT_CAPACITY = 200
	local MIN_CAPACITY = 20
	local MAX_CAPACITY = 2000

	local state = {
		capacity = DEFAULT_CAPACITY,
		captured = 0,
		byAction = {},
		lastError = nil,
		startedAt = Util.now(),
		unsubscribed = false,
	}

	local function newRing(capacity)
		if Core and type(Core.ring) == "function" then
			return Core.ring(capacity)
		end
		local items = {}
		return {
			push = function(value)
				table.insert(items, value)
				if #items > capacity then
					table.remove(items, 1)
				end
			end,
			list = function()
				local copy = {}
				for index, value in ipairs(items) do
					copy[index] = value
				end
				return copy
			end,
			clear = function()
				items = {}
			end,
			count = function()
				return #items
			end,
		}
	end

	local ring = newRing(DEFAULT_CAPACITY)

	local function settingsNow()
		local ok, cfg = pcall(function()
			return Ctx.Config.Get()
		end)
		if ok and type(cfg) == "table" then
			return cfg
		end
		return {}
	end

	-- Every public request goes through the owner lock. The listener below
	-- stays internal and only records while AdminRemoteSpy is on.
	local function allowed()
		local admin = Ctx.Admin
		if admin and type(admin.isOwner) == "function" then
			local ok, result = pcall(admin.isOwner)
			return ok and result == true
		end
		return false
	end

	local function clampCapacity(value)
		local capacity = math.floor(tonumber(value) or DEFAULT_CAPACITY)
		if capacity ~= capacity then
			capacity = DEFAULT_CAPACITY
		end
		if capacity < MIN_CAPACITY then
			capacity = MIN_CAPACITY
		elseif capacity > MAX_CAPACITY then
			capacity = MAX_CAPACITY
		end
		return capacity
	end

	local function resize(capacity)
		if capacity == state.capacity then
			return
		end
		local previous = ring.list()
		state.capacity = capacity
		ring = newRing(capacity)
		local startIndex = #previous - capacity + 1
		if startIndex < 1 then
			startIndex = 1
		end
		for index = startIndex, #previous do
			ring.push(previous[index])
		end
	end

	local function summarise(value)
		local kind = type(value)
		if kind == "string" then
			if #value > 32 then
				return value:sub(1, 32) .. "..."
			end
			return value
		elseif kind == "number" or kind == "boolean" then
			return tostring(value)
		elseif kind == "nil" then
			return "nil"
		elseif kind == "table" then
			local okName, name = pcall(function()
				return value.Name
			end)
			if okName and type(name) == "string" and name ~= "" then
				return name
			end
			return "table"
		end
		local okType, reported = pcall(function()
			if typeof then
				return typeof(value)
			end
			return kind
		end)
		if okType and type(reported) == "string" then
			return reported
		end
		return kind
	end

	local function onAction(kind, ok, ...)
		if state.unsubscribed then
			return
		end
		local settings = settingsNow()
		if settings.AdminRemoteSpy ~= true then
			return
		end
		local capacity = clampCapacity(settings.AdminSpyBuffer)
		if capacity ~= state.capacity then
			pcall(resize, capacity)
		end
		local argCount = select("#", ...)
		local args = table.pack(...)
		local feature = summarise(args[1])
		local action = summarise(args[2])
		local extras = {}
		for index = 3, math.min(argCount, 6) do
			table.insert(extras, summarise(args[index]))
		end
		local summary = feature .. "." .. action
		if #extras > 0 then
			summary = summary .. "(" .. table.concat(extras, ", ") .. ")"
		end
		local entry = {
			at = Util.now(),
			kind = tostring(kind or "post"),
			ok = ok == true,
			feature = feature,
			action = action,
			summary = summary,
			argCount = argCount,
		}
		ring.push(entry)
		state.captured = state.captured + 1
		local key = feature .. "." .. action
		state.byAction[key] = (state.byAction[key] or 0) + 1
	end

	if Ctx.Remotes and type(Ctx.Remotes.onAction) == "function" then
		local ok, unsubscribe = pcall(Ctx.Remotes.onAction, onAction)
		if ok and type(unsubscribe) == "function" then
			state.unsubscribe = unsubscribe
		else
			state.lastError = "the remote listener could not be attached"
		end
	else
		state.lastError = "the remotes module is not available"
	end

	------------------------------------------------------------------
	-- Public API
	------------------------------------------------------------------

	RemoteSpy.isEnabled = function()
		if not allowed() then
			return false
		end
		return settingsNow().AdminRemoteSpy == true
	end

	RemoteSpy.setEnabled = function(value)
		if not allowed() then
			return false
		end
		local enabled = value == true
		Ctx.Config.Set("AdminRemoteSpy", enabled)
		return enabled
	end

	RemoteSpy.clear = function()
		if not allowed() then
			return false
		end
		ring.clear()
		state.byAction = {}
		state.captured = 0
		return true
	end

	RemoteSpy.count = function()
		if not allowed() then
			return 0
		end
		return ring.count()
	end

	-- Newest first list of recorded calls.
	RemoteSpy.list = function(limit)
		if not allowed() then
			return {}
		end
		local all = ring.list()
		local out = {}
		for index = #all, 1, -1 do
			table.insert(out, all[index])
			if limit and #out >= limit then
				break
			end
		end
		return out
	end

	RemoteSpy.recentLines = function(limit)
		if not allowed() then
			return {}
		end
		local entries = RemoteSpy.list(limit or 10)
		local lines = {}
		for _, entry in ipairs(entries) do
			local seconds = math.max(0, (tonumber(entry.at) or state.startedAt) - state.startedAt)
			table.insert(
				lines,
				string.format(
					"-%s %s %s %s",
					Util.formatDuration(seconds),
					tostring(entry.kind or "?"),
					entry.ok == true and "ok" or "fail",
					tostring(entry.summary or "")
				)
			)
		end
		return lines
	end

	RemoteSpy.topActions = function(limit)
		if not allowed() then
			return {}
		end
		local ranked = {}
		for action, count in pairs(state.byAction) do
			table.insert(ranked, { action = action, count = count })
		end
		table.sort(ranked, function(a, b)
			if a.count ~= b.count then
				return a.count > b.count
			end
			return a.action < b.action
		end)
		local out = {}
		for index = 1, math.min(#ranked, limit or 5) do
			table.insert(out, ranked[index])
		end
		return out
	end

	RemoteSpy.summary = function(limit)
		if not allowed() then
			return "Owner only."
		end
		local lines = {}
		table.insert(
			lines,
			string.format(
				"Spy: %s | Captured: %d | Buffer: %d/%d",
				RemoteSpy.isEnabled() and "on" or "off",
				state.captured,
				ring.count(),
				state.capacity
			)
		)
		local top = RemoteSpy.topActions(limit or 4)
		if #top > 0 then
			local parts = {}
			for _, item in ipairs(top) do
				table.insert(parts, string.format("%s x%d", item.action, item.count))
			end
			table.insert(lines, "Top calls: " .. table.concat(parts, ", "))
		else
			table.insert(lines, "Top calls: none yet")
		end
		if state.lastError then
			table.insert(lines, "Last error: " .. tostring(state.lastError))
		end
		return table.concat(lines, "\n")
	end

	RemoteSpy.export = function()
		if not allowed() then
			return false, "owner only"
		end
		if type(writefile) ~= "function" then
			return false, "this executor has no file access"
		end
		if type(makefolder) == "function" then
			pcall(makefolder, "AOTRSuite")
			pcall(makefolder, "AOTRSuite/logs")
		end
		local okDate, stamp = pcall(function()
			return os.date("%Y%m%d-%H%M%S")
		end)
		if not okDate or type(stamp) ~= "string" or stamp == "" then
			stamp = tostring(math.floor(Util.now()))
		end
		local path = "AOTRSuite/logs/remote-spy-" .. stamp .. ".txt"
		if type(isfile) == "function" then
			local suffix = 2
			while suffix <= 100 do
				local okExists, exists = pcall(isfile, path)
				if not okExists or exists ~= true then
					break
				end
				path = "AOTRSuite/logs/remote-spy-" .. stamp .. "-" .. tostring(suffix) .. ".txt"
				suffix = suffix + 1
			end
		end
		local lines = {}
		table.insert(lines, "TekkFarm remote spy log")
		table.insert(lines, "captured: " .. tostring(state.captured))
		table.insert(lines, "buffer: " .. tostring(ring.count()) .. "/" .. tostring(state.capacity))
		table.insert(lines, "")
		for _, entry in ipairs(RemoteSpy.list()) do
			local seconds = math.max(0, (tonumber(entry.at) or state.startedAt) - state.startedAt)
			table.insert(
				lines,
				string.format(
					"[%s] %s %s %s",
					Util.formatDuration(seconds),
					tostring(entry.kind or "?"),
					entry.ok == true and "ok" or "fail",
					tostring(entry.summary or "")
				)
			)
		end
		local okWrite = pcall(writefile, path, table.concat(lines, "\n"))
		if not okWrite then
			return false, "the spy log could not be written"
		end
		return path
	end

	RemoteSpy.destroy = function()
		state.unsubscribed = true
		if type(state.unsubscribe) == "function" then
			pcall(state.unsubscribe)
			state.unsubscribe = nil
		end
		return true
	end

	return RemoteSpy
end
