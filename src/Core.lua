--[[
	AOTR Suite :: Core
	Shared namespace used by every module of the suite.

	It bundles the helpers every feature needs: vector math that also works
	outside of Roblox, tweening, rate limiting, ring buffers, safe calls,
	remote action wrappers, character and blade helpers, and a small
	distributed store shared across scripts of the same executor.

	Nothing in here holds game state. Every helper reads the live context
	when it is called, so respawns and re-joins never use stale handles.
]]

return function(Ctx)
	local Util = Ctx.Util
	local Core = {}

	Core.VERSION = "2.4.3"

	------------------------------------------------------------------
	-- Small helpers
	------------------------------------------------------------------

	Core.now = function()
		return os.clock()
	end

	Core.log = function(...)
		Util.log(...)
	end

	Core.warn = function(...)
		Util.warn(...)
	end

	-- pcall wrapper that records the failure in Diagnostics.
	local failureCounts = {}

	Core.guard = function(name, fn, fallback)
		if type(fn) ~= "function" then
			return function()
				return fallback
			end
		end
		return function(...)
			local results = table.pack(pcall(fn, ...))
			if results[1] then
				return table.unpack(results, 2, results.n)
			end
			local message = tostring(results[2])
			local count = (failureCounts[name] or 0) + 1
			failureCounts[name] = count
			-- Log the first two failures of a name, then stay quiet so a
			-- broken loop does not flood the diagnostics buffer.
			if count <= 2 then
				local diagnostics = Ctx.Diagnostics
				if diagnostics and type(diagnostics.error) == "function" then
					pcall(diagnostics.error, name .. ": " .. message)
				else
					Util.warn(name .. ": " .. message)
				end
			end
			return fallback
		end
	end

	-- One call per interval at most.
	Core.rateLimiter = function(interval)
		local last = -math.huge
		interval = tonumber(interval) or 0
		return function()
			local now = os.clock()
			if now - last >= interval then
				last = now
				return true
			end
			return false
		end
	end

	-- Fixed capacity ring buffer, oldest entries are dropped.
	Core.ring = function(capacity)
		capacity = math.max(1, math.floor(tonumber(capacity) or 32))
		local items = {}
		local head = 0
		local size = 0
		local ring = {}
		ring.push = function(value)
			head = (head % capacity) + 1
			if size < capacity then
				size = size + 1
			end
			items[head] = value
		end
		ring.list = function()
			local out = {}
			local startIndex = size < capacity and 1 or (head % capacity) + 1
			for offset = 0, size - 1 do
				local index = ((startIndex - 1 + offset) % capacity) + 1
				table.insert(out, items[index])
			end
			return out
		end
		ring.count = function()
			return size
		end
		ring.clear = function()
			items = {}
			head = 0
			size = 0
		end
		return ring
	end

	-- Shared store for every script instance in this executor.
	Core.distributed = function(name)
		local genv = (getgenv and getgenv()) or _G
		local store = genv.AOTRDistributed
		if type(store) ~= "table" then
			store = {}
			genv.AOTRDistributed = store
		end
		if type(store[name]) ~= "table" then
			store[name] = {}
		end
		return store[name]
	end

	------------------------------------------------------------------
	-- Vector math (component based so it also runs with the test mock)
	------------------------------------------------------------------

	local vec = {}
	Core.vec = vec

	local function components(value)
		if value == nil then
			return 0, 0, 0
		end
		return value.X or value.x or 0, value.Y or value.y or 0, value.Z or value.z or 0
	end

	vec.zero = function()
		return Vector3.new(0, 0, 0)
	end

	vec.new = function(x, y, z)
		return Vector3.new(x or 0, y or 0, z or 0)
	end

	vec.add = function(a, b)
		local ax, ay, az = components(a)
		local bx, by, bz = components(b)
		return Vector3.new(ax + bx, ay + by, az + bz)
	end

	vec.sub = function(a, b)
		local ax, ay, az = components(a)
		local bx, by, bz = components(b)
		return Vector3.new(ax - bx, ay - by, az - bz)
	end

	vec.scale = function(a, factor)
		local ax, ay, az = components(a)
		factor = tonumber(factor) or 0
		return Vector3.new(ax * factor, ay * factor, az * factor)
	end

	vec.magnitude = function(a)
		local x, y, z = components(a)
		return math.sqrt(x * x + y * y + z * z)
	end

	vec.flat = function(a)
		local x, _, z = components(a)
		return Vector3.new(x, 0, z)
	end

	vec.flatMagnitude = function(a)
		local x, _, z = components(a)
		return math.sqrt(x * x + z * z)
	end

	vec.flatDistance = function(a, b)
		local ax, _, az = components(a)
		local bx, _, bz = components(b)
		local dx, dz = ax - bx, az - bz
		return math.sqrt(dx * dx + dz * dz)
	end

	-- Full 3D distance between two positions.
	vec.distance = function(a, b)
		local ax, ay, az = components(a)
		local bx, by, bz = components(b)
		local dx, dy, dz = ax - bx, ay - by, az - bz
		return math.sqrt(dx * dx + dy * dy + dz * dz)
	end

	-- Zero safe unit vector.
	vec.unit = function(a)
		local length = vec.magnitude(a)
		if length < 1e-6 then
			return Vector3.new(0, 0, 0)
		end
		return vec.scale(a, 1 / length)
	end

	vec.lerp = function(a, b, t)
		t = Util.clamp(t, 0, 1)
		local ax, ay, az = components(a)
		local bx, by, bz = components(b)
		return Vector3.new(
			ax + (bx - ax) * t,
			ay + (by - ay) * t,
			az + (bz - az) * t
		)
	end

	vec.clampMagnitude = function(a, maximum)
		local length = vec.magnitude(a)
		maximum = tonumber(maximum) or 0
		if length <= maximum or length < 1e-6 then
			return a
		end
		if maximum <= 0 then
			return Vector3.new(0, 0, 0)
		end
		return vec.scale(a, maximum / length)
	end

	vec.isFinite = function(a)
		if a == nil then
			return false
		end
		local x, y, z = components(a)
		return x == x and y == y and z == z
			and x ~= math.huge and x ~= -math.huge
			and y ~= math.huge and y ~= -math.huge
			and z ~= math.huge and z ~= -math.huge
	end

	-- True for a live Roblox Vector3 (type() reports "vector" for it in
	-- Luau), a mock Vector3 table or a userdata with finite vector fields.
	vec.isVector = function(a)
		if a == nil then
			return false
		end
		local kind = type(a)
		if kind ~= "table" and kind ~= "userdata" and kind ~= "vector" then
			return false
		end
		return vec.isFinite(a)
	end

	-- Dot product of two vectors (live Vector3 or mock table).
	vec.dot = function(a, b)
		local ax, ay, az = components(a)
		local bx, by, bz = components(b)
		return ax * bx + ay * by + az * bz
	end

	-- Cubic Bezier interpolation.
	vec.bezier = function(p0, p1, p2, p3, t)
		t = Util.clamp(t, 0, 1)
		local u = 1 - t
		local a = u * u * u
		local b = 3 * u * u * t
		local c = 3 * u * t * t
		local d = t * t * t
		local x0, y0, z0 = components(p0)
		local x1, y1, z1 = components(p1)
		local x2, y2, z2 = components(p2)
		local x3, y3, z3 = components(p3)
		return Vector3.new(
			x0 * a + x1 * b + x2 * c + x3 * d,
			y0 * a + y1 * b + y2 * c + y3 * d,
			z0 * a + z1 * b + z2 * c + z3 * d
		)
	end

	-- Point on a circle around `center` at `angle` radians.
	vec.orbit = function(center, angle, radius, height)
		local cx, cy, cz = components(center)
		radius = tonumber(radius) or 0
		height = tonumber(height) or 0
		return Vector3.new(
			cx + math.cos(angle) * radius,
			cy + height,
			cz + math.sin(angle) * radius
		)
	end

	-- Horizontal tangent of a radial vector, used for orbiting.
	vec.tangent = function(radial)
		local x, _, z = components(radial)
		return Vector3.new(-z, 0, x)
	end

	-- Safe CFrame lerp with a Vector3 fallback for the mock.
	vec.cframeLerp = function(a, b, alpha)
		if a == nil then
			return b
		end
		if b == nil then
			return a
		end
		alpha = Util.clamp(alpha, 0, 1)
		if type(a) == "table" and type(a.Lerp) == "function" then
			local ok, result = pcall(function()
				return a:Lerp(b, alpha)
			end)
			if ok and result ~= nil then
				return result
			end
		end
		local ax, ay, az = components(a.Position or a)
		local bx, by, bz = components(b.Position or b)
		return CFrame.new(Vector3.new(
			ax + (bx - ax) * alpha,
			ay + (by - ay) * alpha,
			az + (bz - az) * alpha
		))
	end

	-- CFrame that looks from `fromPos` to `toPos` without rotating about Z.
	vec.lookAt = function(fromPos, toPos)
		if CFrame.lookAt then
			local ok, result = pcall(function()
				return CFrame.lookAt(fromPos, toPos)
			end)
			if ok and result ~= nil then
				return result
			end
		end
		if CFrame.new then
			local ok, result = pcall(function()
				return CFrame.new(fromPos, toPos)
			end)
			if ok and result ~= nil then
				return result
			end
		end
		return CFrame.new(fromPos)
	end

	------------------------------------------------------------------
	-- Tweening
	------------------------------------------------------------------

	-- Creates and plays a tween. Returns the tween or nil when the
	-- environment does not support it (for example in the test mock).
	Core.tween = function(instance, goal, duration, style)
		if not instance or type(goal) ~= "table" then
			return nil
		end
		local ok, tween = pcall(function()
			local service = game:GetService("TweenService")
			if not service then
				return nil
			end
			local info = TweenInfo.new(duration or 0.2, style or Enum.EasingStyle.Sine, Enum.EasingDirection.Out)
			local created = service:Create(instance, info, goal)
			if created then
				created:Play()
			end
			return created
		end)
		if ok then
			return tween
		end
		return nil
	end

	------------------------------------------------------------------
	-- Character helpers
	------------------------------------------------------------------

	-- Fresh handles for the local character. `rig` is the custom rig
	-- model the game parents to the character (Rig_<PlayerName>).
	Core.player = function()
		local player = Util.refreshLocalPlayer()
		local character = player and player.Character
		if not character then
			return nil, nil, nil, nil
		end
		local root = character:FindFirstChild("HumanoidRootPart")
		local humanoid = character:FindFirstChildOfClass("Humanoid")
		local rig = character:FindFirstChild("Rig_" .. tostring(player.Name))
		return character, root, humanoid, rig
	end

	-- Blade state from the rig: LeftHand.Blade_1 transparency and the
	-- Left_3 "Used" attribute, the same signals Tekkit Hub relies on.
	Core.bladeState = function()
		local _, _, _, rig = Core.player()
		local result = { broken = false, sets = nil, blade = nil }
		if not rig then
			return result.broken, result.sets, result.blade
		end
		local leftHand = rig:FindFirstChild("LeftHand")
		local blade = leftHand and leftHand:FindFirstChild("Blade_1")
		result.blade = blade
		if blade and type(blade.Transparency) == "number" and blade.Transparency >= 1 then
			result.broken = true
			local sets = 3
			for _, child in ipairs(rig:GetChildren()) do
				local mark = child:FindFirstChild("Left_3")
				if mark then
					local ok, used = pcall(function()
						return mark:GetAttribute("Used")
					end)
					if ok and used then
						sets = 0
					end
					break
				end
			end
			result.sets = sets
		end
		return result.broken, result.sets, result.blade
	end

	-- Requests a blade reload from the server (Blades.Reload).
	Core.reloadBlades = function()
		if Ctx.Remotes and type(Ctx.Remotes.post) == "function" then
			return Ctx.Remotes.post("Blades", "Reload")
		end
		return false
	end

	-- Requests a gas/blade refill at a station (Attacks.Reload, station).
	Core.reloadAtStation = function(station)
		if Ctx.Remotes and type(Ctx.Remotes.post) == "function" then
			return Ctx.Remotes.post("Attacks", "Reload", station)
		end
		return false
	end

	Core.hitbox = function(part, damage, critical)
		if Ctx.Remotes and type(Ctx.Remotes.registerHitbox) == "function" then
			return Ctx.Remotes.registerHitbox(part, damage, critical)
		end
		return false
	end

	Core.slash = function(active)
		if Ctx.Remotes and type(Ctx.Remotes.post) == "function" then
			if active == false then
				return Ctx.Remotes.post("Attacks", "Slash", false)
			end
			return Ctx.Remotes.post("Attacks", "Slash", true)
		end
		return false
	end

	Core.slashRelease = function()
		return Core.slash(false)
	end

	Core.spear = function(position)
		if Ctx.Remotes and type(Ctx.Remotes.fireSpears) == "function" then
			return Ctx.Remotes.fireSpears(position)
		end
		return false
	end

	Core.refill = function()
		if Ctx.Remotes and type(Ctx.Remotes.refill) == "function" then
			return Ctx.Remotes.refill()
		end
		return false
	end

	Core.distance = function(a, b)
		return vec.distance(a, b)
	end

	-- Connection bag: keeps every RBXScriptConnection in one place so a
	-- module can disconnect all of them in a single call.
	Core.connections = function()
		local items = {}
		local bag = {}
		bag.add = function(connection)
			if connection ~= nil then
				table.insert(items, connection)
			end
			return connection
		end
		bag.disconnectAll = function()
			for index = #items, 1, -1 do
				local connection = items[index]
				items[index] = nil
				pcall(function()
					if connection and type(connection.Disconnect) == "function" then
						connection:Disconnect()
					end
				end)
			end
		end
		bag.count = function()
			return #items
		end
		return bag
	end

	-- Nil-safe numeric setting reader with an optional range clamp.
	Core.number = function(value, default, minimum, maximum)
		local number = tonumber(value)
		if number == nil or number ~= number then
			number = default
		end
		if number == nil then
			return nil
		end
		if minimum ~= nil and number < minimum then
			number = minimum
		end
		if maximum ~= nil and number > maximum then
			number = maximum
		end
		return number
	end

	return Core
end
