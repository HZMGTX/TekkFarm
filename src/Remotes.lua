--[[
	AOTR Suite :: Remotes
	Thin wrapper around the Attack on Titan: Revolution server API.

	The game exposes a single action dispatcher:

		ReplicatedStorage.Assets.Remotes.POST   (RemoteEvent)
		ReplicatedStorage.Assets.Remotes.GET    (RemoteFunction, RemoteEvent in some builds)

	`POST:FireServer(<Category>, <Action>, ...)` performs the action.
	Categories observed in the live game:
		S_Equipment / Equipment / Character / Attacks / Hitboxes
	Called actions: `GET:InvokeServer("S_Missions", "Create" | "Modify" |
	"Start" | "Leave" | "Join", ...)` runs the lobby mission flow.

	Every call is recorded in a small history ring so the diagnostics tab
	can show a live remote logger. Listeners registered with `onAction`
	receive `(kind, ok, ...args)` where kind is "post" or "invoke", ok is
	true when the call did not error, and the args are the original call
	arguments. Listener failures are swallowed and never break a call.
]]

return function(Ctx)
	local Util = Ctx.Util
	local Remotes = {}

	local ReplicatedStorage = game:GetService("ReplicatedStorage")

	local postRemote = nil
	local getRemote = nil
	local resolvedAt = 0

	------------------------------------------------------------------
	-- Remote logger state
	------------------------------------------------------------------

	local HISTORY_CAPACITY = 120
	local listeners = {}
	local stats = { posts = 0, invokes = 0, failures = 0 }
	Remotes.stats = stats

	local historyRing
	if Ctx.Core and type(Ctx.Core.ring) == "function" then
		historyRing = Ctx.Core.ring(HISTORY_CAPACITY)
	else
		local items = {}
		historyRing = {
			push = function(value)
				table.insert(items, value)
				if #items > HISTORY_CAPACITY then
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

	local function summarize(value)
		local valueType = type(value)
		if typeof then
			local okType, reported = pcall(typeof, value)
			if okType and reported then
				valueType = reported
			end
		end
		if valueType == "string" then
			local text = value
			if #text > 40 then
				return text:sub(1, 40) .. "..."
			end
			return text
		elseif valueType == "number" or valueType == "boolean" then
			return tostring(value)
		elseif valueType == "Vector3" then
			return string.format("(%.1f, %.1f, %.1f)", value.X or 0, value.Y or 0, value.Z or 0)
		elseif valueType == "Instance" then
			local ok, name = pcall(function()
				return tostring(value.Name or value.ClassName or "Instance")
			end)
			if ok then
				return name
			end
			return "Instance"
		elseif valueType == "nil" then
			return "nil"
		end
		return valueType
	end

	local function record(kind, ok, args, argCount)
		if kind == "invoke" then
			stats.invokes = stats.invokes + 1
		else
			stats.posts = stats.posts + 1
		end
		if not ok then
			stats.failures = stats.failures + 1
		end

		local feature = summarize(args[1])
		local action = summarize(args[2])
		local parts = {}
		for index = 3, math.min(argCount, 6) do
			table.insert(parts, summarize(args[index]))
		end
		local summary = feature .. "." .. action
		if #parts > 0 then
			summary = summary .. "(" .. table.concat(parts, ", ") .. ")"
		end

		historyRing.push({
			at = Util.now(),
			kind = kind,
			ok = ok == true,
			feature = feature,
			action = action,
			summary = summary,
		})

		if #listeners > 0 then
			local snapshot = {}
			for index, listener in ipairs(listeners) do
				snapshot[index] = listener
			end
			for _, listener in ipairs(snapshot) do
				pcall(listener, kind, ok == true, table.unpack(args, 1, argCount))
			end
		end
	end

	------------------------------------------------------------------
	-- Resolution
	------------------------------------------------------------------

	local function findRemote(name)
		local candidates = {
			ReplicatedStorage:FindFirstChild("Assets") and ReplicatedStorage.Assets:FindFirstChild("Remotes"),
			ReplicatedStorage:FindFirstChild("Remotes"),
		}
		for _, container in ipairs(candidates) do
			if container then
				local direct = container:FindFirstChild(name)
				if direct then
					return direct
				end
			end
		end
		-- Deep fallback: the game occasionally nests the remotes deeper.
		return Util.findDeep(ReplicatedStorage, function(node)
			return node.Name == name and (node:IsA("RemoteEvent") or node:IsA("RemoteFunction"))
		end, 6)
	end

	local function stillAttached(remote)
		if remote == nil then
			return false
		end
		local ok, parent = pcall(function()
			return remote.Parent
		end)
		return ok and parent ~= nil
	end

	Remotes.resolve = function(force)
		if not force and (Util.now() - resolvedAt) < 30 then
			if postRemote or getRemote then
				if not postRemote or stillAttached(postRemote) then
					if not getRemote or stillAttached(getRemote) then
						return postRemote, getRemote
					end
				end
			end
		end
		if postRemote and not stillAttached(postRemote) then
			postRemote = nil
		end
		if getRemote and not stillAttached(getRemote) then
			getRemote = nil
		end
		postRemote = findRemote("POST")
		getRemote = findRemote("GET")
		resolvedAt = Util.now()
		return postRemote, getRemote
	end

	Remotes.post = function(...)
		local args = table.pack(...)
		local remote = Remotes.resolve()
		if not remote then
			record("post", false, args, args.n)
			return false
		end
		local ok = pcall(function()
			remote:FireServer(table.unpack(args, 1, args.n))
		end)
		if not ok then
			-- A destroyed or renamed remote is looked up again next time.
			postRemote = nil
		end
		record("post", ok == true, args, args.n)
		return ok == true
	end

	Remotes.invoke = function(...)
		local args = table.pack(...)
		local post, get = Remotes.resolve()
		-- The game answers its `S_*` calls on GET (for example
		-- GET:InvokeServer("S_Missions", "Create", map)), so GET is preferred
		-- and POST is only the fallback when GET is missing.
		local remote = get or post
		if not remote then
			record("invoke", false, args, args.n)
			return nil
		end
		local isFunction = false
		local okType, result = pcall(function()
			return remote:IsA("RemoteFunction")
		end)
		if okType then
			isFunction = result == true
		end
		if isFunction then
			local ok, value = pcall(function()
				return remote:InvokeServer(table.unpack(args, 1, args.n))
			end)
			if ok then
				record("invoke", true, args, args.n)
				return value
			end
			-- The remote stays cached: a server side error or a timeout does
			-- not mean the RemoteFunction is gone, and resolve() drops it
			-- itself once it is no longer attached.
			record("invoke", false, args, args.n)
			return nil
		end
		-- GET is a plain RemoteEvent in some builds: fire that remote.
		local okFire = pcall(function()
			remote:FireServer(table.unpack(args, 1, args.n))
		end)
		record("invoke", okFire == true, args, args.n)
		return nil
	end

	------------------------------------------------------------------
	-- Remote logger API
	------------------------------------------------------------------

	-- Registers a listener called as listener(kind, ok, ...args) after
	-- every call. Returns an unsubscribe function.
	Remotes.onAction = function(listener)
		if type(listener) ~= "function" then
			return function() end
		end
		table.insert(listeners, listener)
		local active = true
		return function()
			if not active then
				return
			end
			active = false
			for index, entry in ipairs(listeners) do
				if entry == listener then
					table.remove(listeners, index)
					break
				end
			end
		end
	end

	-- Newest first list of the most recent calls (up to `limit`).
	Remotes.history = function(limit)
		local all = historyRing.list()
		local out = {}
		for index = #all, 1, -1 do
			table.insert(out, all[index])
			if limit and #out >= limit then
				break
			end
		end
		return out
	end

	Remotes.clearHistory = function()
		historyRing.clear()
	end

	------------------------------------------------------------------
	-- Action learning
	------------------------------------------------------------------
	-- The game occasionally renames a category. Instead of hard failing we
	-- remember which spelling worked the last time and try it first.

	local learned = {}

	Remotes.remember = function(feature, action)
		learned[feature] = action
	end

	Remotes.recall = function(feature)
		return learned[feature]
	end

	-- Fires the first candidate signature that does not error.
	-- `candidates` is a list of tables, each table being the argument list.
	Remotes.postAny = function(feature, candidates)
		if type(candidates) ~= "table" or #candidates == 0 then
			return false
		end
		local remembered = learned[feature]
		local ordered = {}
		if remembered then
			table.insert(ordered, remembered)
		end
		for _, candidate in ipairs(candidates) do
			local duplicate = remembered
				and candidate[1] == remembered[1]
				and candidate[2] == remembered[2]
			if not duplicate then
				table.insert(ordered, candidate)
			end
		end
		for _, candidate in ipairs(ordered) do
			local ok = Remotes.post(table.unpack(candidate))
			if ok then
				learned[feature] = candidate
				return true, candidate
			end
		end
		return false
	end

	------------------------------------------------------------------
	-- High level actions used across the suite
	------------------------------------------------------------------

	Remotes.refill = function()
		Remotes.post("S_Equipment", "Refill")
		Remotes.post("Equipment", "Refill")
		Remotes.post("Character", "Refill")
		Remotes.post("Attacks", "Refill")
	end

	-- Registers a hitbox for a server side damage check.
	-- `damage` and `critical` mirror the arguments the game expects.
	Remotes.registerHitbox = function(part, damage, critical)
		if not part or not part.Parent then
			return false
		end
		Remotes.post("Hitboxes", "Register", part, damage or 500, critical or 100)
		return true
	end

	Remotes.slash = function()
		Remotes.post("Attacks", "Slash", true)
		Remotes.post("Attacks", "Slash_Release")
		Remotes.post("Attacks", "M1")
	end

	Remotes.fireSpears = function(position)
		if not position then
			return false
		end
		Remotes.post("S_Equipment", "Spears", "Fire", position)
		Remotes.post("Attacks", "Spears", position)
		return true
	end

	Remotes.getReady = function()
		return getRemote
	end

	return Remotes
end
