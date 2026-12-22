--[[
	AOTR Suite :: test harness
	Runs the pure logic parts of the suite outside of Roblox.

	Usage:
		tools\luau\luau.exe tools\test.lua
]]

--------------------------------------------------------------------------------
-- Mock environment
--------------------------------------------------------------------------------

local failures = 0
local checks = 0

local function check(name, condition, detail)
	checks = checks + 1
	if condition then
		print(("  ok   %s"):format(name))
	else
		failures = failures + 1
		print(("  FAIL %s%s"):format(name, detail and (" -> " .. tostring(detail)) or ""))
	end
end

local function section(title)
	print("")
	print("== " .. title .. " ==")
end

-- Minimal JSON encoder and decoder, enough for the config files.
local function jsonEncode(value)
	local kind = type(value)
	if kind == "number" or kind == "boolean" then
		return tostring(value)
	elseif kind == "string" then
		-- The parentheses matter, gsub returns the string and the count.
		return (string.format("%q", value):gsub("\\\n", "\\n"))
	elseif kind == "table" then
		local isArray = #value > 0
		local parts = {}
		if isArray then
			for _, item in ipairs(value) do
				table.insert(parts, jsonEncode(item))
			end
			return "[" .. table.concat(parts, ",") .. "]"
		end
		local keys = {}
		for key in pairs(value) do
			table.insert(keys, key)
		end
		table.sort(keys, function(a, b)
			return tostring(a) < tostring(b)
		end)
		for _, key in ipairs(keys) do
			table.insert(parts, string.format("%q:%s", tostring(key), jsonEncode(value[key])))
		end
		return "{" .. table.concat(parts, ",") .. "}"
	end
	return "null"
end

local function jsonDecode(text)
	-- Note: the "^" anchor of a Lua pattern is relative to the start of
	-- the whole string, not to the init position, so the parser walks the
	-- text with explicit indexes instead of patterns with an anchor.
	local function skipWhitespace(position)
		while position <= #text and text:sub(position, position):match("%s") do
			position = position + 1
		end
		return position
	end
	local function parseValue(position)
		local char = text:sub(position, position)
		if char == "{" then
			local result = {}
			position = position + 1
			while true do
				position = skipWhitespace(position)
				if text:sub(position, position) == "}" then
					return result, position + 1
				end
				local startPos, endPos, key = text:find('"([^"]*)"', position)
				if not key or startPos ~= position then
					error("bad json key at " .. position)
				end
				position = skipWhitespace(endPos + 1)
				if text:sub(position, position) ~= ":" then
					error("bad json at " .. position)
				end
				position = skipWhitespace(position + 1)
				local value
				value, position = parseValue(position)
				result[key] = value
				position = skipWhitespace(position)
				local separator = text:sub(position, position)
				if separator == "," then
					position = position + 1
				elseif separator ~= "}" then
					error("bad json separator at " .. position)
				end
			end
		elseif char == "[" then
			local result = {}
			position = position + 1
			while true do
				position = skipWhitespace(position)
				if text:sub(position, position) == "]" then
					return result, position + 1
				end
				local value
				value, position = parseValue(position)
				table.insert(result, value)
				position = skipWhitespace(position)
				local separator = text:sub(position, position)
				if separator == "," then
					position = position + 1
				elseif separator ~= "]" then
					error("bad json separator at " .. position)
				end
			end
		elseif char == '"' then
			local startPos, endPos, value = text:find('"([^"]*)"', position)
			if not value or startPos ~= position then
				error("bad json string at " .. position)
			end
			return value, endPos + 1
		elseif text:sub(position, position + 3) == "true" then
			return true, position + 4
		elseif text:sub(position, position + 4) == "false" then
			return false, position + 5
		elseif text:sub(position, position + 3) == "null" then
			return nil, position + 4
		else
			-- No anchor here, "^" is relative to the start of the whole
			-- string and not to the init position.
			local startPos, endPos = text:find("-?%d+%.?%d*[eE]?[-+]?%d*", position)
			if not startPos or startPos ~= position then
				error("bad json value at " .. position .. " char=[" .. text:sub(position, position + 8) .. "] len=" .. #text)
			end
			return tonumber(text:sub(startPos, endPos)), endPos + 1
		end
	end
	local position = skipWhitespace(1)
	local value
	value = parseValue(position)
	return value
end

-- Fake instances
local function newInstance(className, name)
	local instance = {
		ClassName = className,
		Name = name or className,
		Parent = nil,
		Children = {},
		Attributes = {},
	}
	instance.__typename = "Instance"
	function instance:IsA(class)
		return class == self.ClassName
	end
	function instance:FindFirstChild(childName, recursive)
		for _, child in ipairs(self.Children) do
			if child.Name == childName then
				return child
			end
			if recursive then
				local found = child:FindFirstChild(childName, true)
				if found then
					return found
				end
			end
		end
		return nil
	end
	function instance:FindFirstChildOfClass(class)
		for _, child in ipairs(self.Children) do
			if child.ClassName == class then
				return child
			end
		end
		return nil
	end
	function instance:GetChildren()
		return self.Children
	end
	function instance:GetDescendants()
		local result = {}
		for _, child in ipairs(self.Children) do
			table.insert(result, child)
			for _, nested in ipairs(child:GetDescendants()) do
				table.insert(result, nested)
			end
		end
		return result
	end
	function instance:GetAttribute(key)
		return self.Attributes[key]
	end
	function instance:SetAttribute(key, value)
		self.Attributes[key] = value
	end
	function instance:GetAttributes()
		return self.Attributes
	end
	function instance:FindFirstChildWhichIsA(class, recursive)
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
	function instance:FindFirstAncestorOfClass(class)
		local current = self.Parent
		while current do
			if current:IsA(class) then
				return current
			end
			current = current.Parent
		end
		return nil
	end
	function instance:GetFullName()
		local path = self.Name
		local current = self.Parent
		while current do
			path = current.Name .. "." .. path
			current = current.Parent
		end
		return path
	end
	function instance:AddChild(child)
		child.Parent = self
		table.insert(self.Children, child)
		return child
	end
	return instance
end

-- Fake filesystem
local files = {}
local folders = {}

local function normalize(path)
	return (path:gsub("\\", "/"))
end

local filesApi = {
	writefile = function(path, content)
		files[normalize(path)] = content
	end,
	readfile = function(path)
		local key = normalize(path)
		local content = files[key]
		if content == nil then
			error("file not found: " .. key)
		end
		return content
	end,
	isfile = function(path)
		return files[normalize(path)] ~= nil
	end,
	delfile = function(path)
		files[normalize(path)] = nil
	end,
	makefolder = function(path)
		folders[normalize(path)] = true
	end,
	isfolder = function(path)
		return folders[normalize(path)] == true
	end,
	listfiles = function(path)
		local prefix = normalize(path) .. "/"
		local result = {}
		for key in pairs(files) do
			if key:sub(1, #prefix) == prefix then
				table.insert(result, key)
			end
		end
		table.sort(result)
		return result
	end,
}

local genv = {}

local mockWorkspace = newInstance("Workspace", "Workspace")
local mockPlayer = newInstance("Player", "Tester")
mockPlayer.Name = "Tester"
mockPlayer.DisplayName = "Tester"
mockPlayer.Character = newInstance("Model", "Character")
local mockRoot = newInstance("BasePart", "HumanoidRootPart")
mockPlayer.Character:AddChild(mockRoot)

local mockPlayers = newInstance("Players", "Players")
mockPlayers.LocalPlayer = mockPlayer
mockPlayers.GetPropertyChangedSignal = function()
	return { Wait = function() end }
end

local mockHttp = newInstance("HttpService", "HttpService")
mockHttp.JSONEncode = function(_, value)
	return jsonEncode(value)
end
mockHttp.JSONDecode = function(_, text)
	return jsonDecode(text)
end

local mockRun = newInstance("RunService", "RunService")
mockRun.Heartbeat = { Connect = function() return { Disconnect = function() end } end }
mockRun.RenderStepped = { Connect = function() return { Disconnect = function() end } end }
mockRun.Stepped = { Connect = function() return { Disconnect = function() end } end }

local mockVim = newInstance("VirtualInputManager", "VirtualInputManager")
mockVim.SendMouseButtonEvent = function() end
mockVim.SendKeyEvent = function() end

local services = {
	Players = mockPlayers,
	Workspace = mockWorkspace,
	HttpService = mockHttp,
	RunService = mockRun,
	VirtualInputManager = mockVim,
	TweenService = newInstance("TweenService", "TweenService"),
	UserInputService = newInstance("UserInputService", "UserInputService"),
	ReplicatedStorage = newInstance("ReplicatedStorage", "ReplicatedStorage"),
}

local mockGame = {
	GetService = function(_, name)
		return services[name] or newInstance(name, name)
	end,
	HttpGet = function()
		return ""
	end,
}

-- Globals
getgenv = function()
	return genv
end
writefile = filesApi.writefile
readfile = filesApi.readfile
isfile = filesApi.isfile
delfile = filesApi.delfile
makefolder = filesApi.makefolder
isfolder = filesApi.isfolder
listfiles = filesApi.listfiles
game = mockGame
workspace = mockWorkspace
task = {
	wait = function() end,
	spawn = function(fn)
		fn()
	end,
	delay = function(_, fn)
		fn()
	end,
	cancel = function() end,
}
warn = function(...) end
-- Roblox exposes typeof, the mock implements it the same way.
typeof = function(value)
	if type(value) == "table" then
		local tag = rawget(value, "__typename")
		if tag then
			return tag
		end
	end
	return type(value)
end

--------------------------------------------------------------------------------
-- Module loading
--------------------------------------------------------------------------------
-- The standalone Luau CLI has no io library, so the modules are pulled in
-- with require. The environment of the returned factory is switched to the
-- test environment so the mocks are visible inside the module.

local function loadModule(relativePath)
	local factory = require((relativePath:gsub("%.lua$", "")))
	setfenv(factory, getfenv(0))
	return factory
end

--------------------------------------------------------------------------------
-- Tests
--------------------------------------------------------------------------------

section("Util")
local ctx = { state = {} }
ctx.Util = loadModule("../src/Util.lua")(ctx)
local Util = ctx.Util

check("formatNumber 1500", Util.formatNumber(1500) == "1.5K", Util.formatNumber(1500))
check("formatNumber 2500000", Util.formatNumber(2500000) == "2.50M", Util.formatNumber(2500000))
check("formatDuration 95", Util.formatDuration(95) == "01:35", Util.formatDuration(95))
check("formatDuration 3725", Util.formatDuration(3725) == "01:02:05", Util.formatDuration(3725))
check("sanitizeName strips", Util.sanitizeName("my farm/config!") == "my farmconfig", Util.sanitizeName("my farm/config!"))
check("sanitizeName empty", Util.sanitizeName("") == "default")
check("clamp high", Util.clamp(50, 1, 10) == 10)
check("clamp low", Util.clamp(-5, 1, 10) == 1)

local merged = Util.deepMerge({ a = 1, nested = { x = 1, y = 2 } }, { nested = { y = 9 } })
check("deepMerge keeps siblings", merged.nested.x == 1 and merged.nested.y == 9)
check("deepMerge keeps base", merged.a == 1)

section("Config")
local Config = loadModule("../src/Config.lua")(ctx)
ctx.Config = Config

genv.TekkitConfig = { AutoFarm = true, HoverHeight = 999, Extra = { A = 1 } }
Config.AutoLoad()
check("auto load merges TekkitConfig", Config.Get().AutoFarm == true)
check("auto load keeps Tekkit values", Config.Get().HoverHeight == 999)
check("auto load keeps defaults", Config.Get().AutoFarm == true and Config.Get().TargetPriority == "Closest")
check("external table is merged, not replaced", type(Config.Get().Extra) == "table")

Config.Set("HoverHeight", 300)
check("Set writes a dotted path", Config.Get().HoverHeight == 300)
Config.Set("Farm.NotThere", 5)
check("Set creates missing tables", Config.Get().Farm.NotThere == 5)

Config.New("farm one")
Config.Set("HoverHeight", 123)
check("save succeeds", Config.Save() == true)
check("file exists on disk", filesApi.isfile("AOTRSuite/configs/farm one.json") == true)

Config.Set("HoverHeight", 456)
check("load restores the value", Config.loadProfile("farm one") == true and Config.Get().HoverHeight == 123)
check("active profile is written", filesApi.readfile("AOTRSuite/active.txt") == "farm one")

-- Duplicated files that only differ in case or spacing are collapsed.
filesApi.writefile("AOTRSuite/configs/FarmOne.json", "{}")
filesApi.writefile("AOTRSuite/configs/second.json", "{}")
local profiles = Config.listProfiles()
local names = {}
for _, profile in ipairs(profiles) do
	names[profile.name] = true
end
local count = 0
for _ in pairs(names) do
	count = count + 1
end
check("duplicate profiles are collapsed", count == 2, "count=" .. count)

-- Saving removes the case variant duplicate.
Config.Set("HoverHeight", 321)
Config.Save("farm one")
check("duplicate file removed on save", filesApi.isfile("AOTRSuite/configs/FarmOne.json") == false)
check("the other profile survives", filesApi.isfile("AOTRSuite/configs/second.json") == true)

-- A concurrent load must not corrupt the state.
Config.Set("HoverHeight", 1)
Config.loadProfile("farm one")
local first = Config.Get().HoverHeight
Config.loadProfile("farm one")
check("repeated loads stay consistent", Config.Get().HoverHeight == first and first == 321, tostring(Config.Get().HoverHeight))

-- Schema v2: new keys, type repair, migration backup and reload.
check(
	"the new schema keys are in the defaults",
	Config.DEFAULTS.CombatCombo == false and Config.DEFAULTS.RaidEnrageGuard == false and Config.DEFAULTS.ShifterBurstOnAwaken == false
		and Config.DEFAULTS.RollSessionLimit == 0 and Config.DEFAULTS.HopPingCheck == false and Config.DEFAULTS.MacroSpeed == 1
		and Config.DEFAULTS.UiOpacity == 100 and Config.DEFAULTS.EspMaxDistance == 0 and type(Config.DEFAULTS.ProximityWhitelist) == "table"
		and Config.DEFAULTS.AutoPotato == false and Config.DEFAULTS.WatchdogMaxRestarts == 0
		and Config.DEFAULTS.ConfigSchema == Config.SCHEMA_VERSION
)

local legacyRaw = '{"HoverHeight":"777","TitanEsp":"yes","Keybinds":{"ToggleFarm":"F4"},"PromoCodes":["LEGACY"],"LegacyCustom":{"keep":true}}'
filesApi.writefile("AOTRSuite/configs/legacy.json", legacyRaw)
local legacyLoaded = Config.loadProfile("legacy")
local migrated = Config.Get()
check("legacy profile loads through migration", legacyLoaded == true)
check("legacy numeric strings are coerced", migrated.HoverHeight == 777, tostring(migrated.HoverHeight))
check("legacy wrong types fall back to defaults", migrated.TitanEsp == false)
check("missing v2 keys get their defaults", migrated.CombatCombo == false and migrated.WatchdogMaxRestarts == 0 and type(migrated.ProximityWhitelist) == "table")
check("legacy schema is upgraded", migrated.ConfigSchema == Config.SCHEMA_VERSION)
check("partial keybinds are filled and kept", migrated.Keybinds.ToggleFarm == "F4" and migrated.Keybinds.ToggleUI == "RightShift")
check("lists are preserved", migrated.PromoCodes[1] == "LEGACY" and #migrated.PromoCodes == 1)
check("unknown keys survive migration", type(migrated.LegacyCustom) == "table" and migrated.LegacyCustom.keep == true)
check(
	"legacy profile is backed up before migration",
	filesApi.isfile("AOTRSuite/configs/backups/legacy-v1.json") == true and Config.lastMigration ~= nil and Config.lastMigration.from == 1 and Config.lastMigration.to == Config.SCHEMA_VERSION,
	tostring(Config.lastMigration and Config.lastMigration.backup)
)
check("backup keeps the original file", filesApi.readfile("AOTRSuite/configs/backups/legacy-v1.json") == legacyRaw)
local listedProfiles = Config.listProfiles()
local legacyListed = false
local backupListed = false
for _, profile in ipairs(listedProfiles) do
	if profile.name == "legacy" then
		legacyListed = true
	elseif profile.name == "legacy-v1" or tostring(profile.name):find("backups", 1, true) ~= nil then
		backupListed = true
	end
end
check("backup files are not listed as profiles", legacyListed == true and backupListed == false)
Config.Set("HoverHeight", 778)
check("migrated profile saves", Config.Save("legacy") == true)
check("migrated profile reloads with the schema", Config.loadProfile("legacy") == true and Config.Get().HoverHeight == 778 and Config.Get().ConfigSchema == Config.SCHEMA_VERSION)
check("migrating twice is stable", Config.migrate(Config.migrate(Config.Get())).HoverHeight == 778)
filesApi.writefile("AOTRSuite/configs/broken.json", "{not json")
check("malformed profile is rejected without a crash", Config.loadProfile("broken") == false)
Config.Delete("legacy")

check("safety timer minimum is 30", (function()
	local Safety = loadModule("../src/Safety.lua")({ Util = Util, Config = Config, GameUI = {}, Targets = {} })
	Config.Set("SafetyTime", 5)
	local ok = Safety.timerAmount() == 30
	Config.Set("SafetyTime", 120)
	ok = ok and Safety.timerAmount() == 120
	return ok
end)())

section("Targets")
local Targets = loadModule("../src/Targets.lua")(ctx)
ctx.Targets = Targets

local function makeTitan(name, distance, options)
	options = options or {}
	local model = newInstance("Model", name)
	local hitboxes = newInstance("Folder", "Hitboxes")
	local hit = newInstance("Folder", "Hit")
	local nape = newInstance("BasePart", "Nape")
	hit:AddChild(nape)
	hitboxes:AddChild(hit)
	model:AddChild(hitboxes)
	local humanoid = newInstance("Humanoid", "Humanoid")
	humanoid.Health = options.hp or 100
	model:AddChild(humanoid)
	if options.immune then
		model:SetAttribute("Immune", true)
	end
	if options.protecting then
		model:SetAttribute("ProtectingBoats", true)
	end
	-- The titan has to live in the world, otherwise it counts as removed.
	model.Parent = mockWorkspace
	return {
		model = model,
		nape = nape,
		humanoid = humanoid,
		dist = distance,
		isBoss = options.boss or false,
		isCrawler = false,
		isAbnormal = false,
		isArmored = options.armored or false,
		isImmune = options.immune or false,
		isProtectingBoats = options.protecting or false,
	}
end

local list = {
	makeTitan("Normal", 100),
	makeTitan("Boss", 500, { boss = true }),
	makeTitan("Armored", 50, { armored = true, protecting = true }),
	makeTitan("Immune", 20, { immune = true, boss = true }),
}

local sorted = Targets.sort({ table.unpack(list) }, "Closest")
check("sort by distance puts the closest first", sorted[1].model.Name == "Immune", sorted[1].model.Name)
check("sort by distance keeps the order", sorted[2].model.Name == "Armored" and sorted[3].model.Name == "Normal", sorted[3].model.Name)

local picked = Targets.pick({ table.unpack(list) }, "Closest")
check("immune titan is never picked", picked ~= nil and picked.model.Name ~= "Immune", picked and picked.model.Name)
check("armored titan protecting the boats is skipped", picked ~= nil and picked.model.Name ~= "Armored", picked and picked.model.Name)
check("a valid titan is picked", picked ~= nil and picked.model.Name == "Normal", picked and picked.model.Name)

local pickedBoss = Targets.pick({ table.unpack(list) }, "Bosses First")
check("boss priority skips the immune boss", pickedBoss and pickedBoss.model.Name == "Boss", pickedBoss and pickedBoss.model.Name)

section("Stats")
local Stats = loadModule("../src/Stats.lua")(ctx)
ctx.Stats = Stats
local leaderstats = newInstance("Folder", "leaderstats")
local pumpkins = newInstance("IntValue", "Pumpkins")
pumpkins.Value = 4200
local gems = newInstance("IntValue", "Gems")
gems.Value = 15
leaderstats:AddChild(pumpkins)
leaderstats:AddChild(gems)
mockPlayer:AddChild(leaderstats)

check("reads Pumpkins", Stats.readCurrency("Pumpkins") == 4200, tostring(Stats.readCurrency("Pumpkins")))
check("reads Gems", Stats.readCurrency("Gems") == 15)
local snapshot = Stats.snapshot()
check("snapshot carries Pumpkins", snapshot.Pumpkins == 4200)

section("Remotes")
local Remotes = loadModule("../src/Remotes.lua")(ctx)
ctx.Remotes = Remotes
local postRemote = newInstance("RemoteEvent", "POST")
postRemote.FireServer = function() end
local remotesFolder = newInstance("Folder", "Remotes")
remotesFolder:AddChild(postRemote)
services.ReplicatedStorage:AddChild(remotesFolder)

local resolvedPost = Remotes.resolve(true)
check("resolves the POST remote", resolvedPost == postRemote)
check("post does not error", Remotes.post("Attacks", "M1") == true)
check("refill does not error", pcall(Remotes.refill) == true)

-- The game answers `S_*` calls on GET (a RemoteFunction): invoke has to use
-- it, return the server's value, and fall back to POST when GET is gone.
local getParty = { Name = "Shiganshina" }
local getCalls = {}
local getRemote = newInstance("RemoteFunction", "GET")
getRemote.InvokeServer = function(_, ...)
	table.insert(getCalls, table.pack(...))
	if select(2, ...) == "Create" then
		return getParty
	end
	return "job-1"
end
remotesFolder:AddChild(getRemote)
local resolvedPostAgain, resolvedGet = Remotes.resolve(true)
check("resolve reports POST and GET", resolvedPostAgain == postRemote and resolvedGet == getRemote)
local created = Remotes.invoke("S_Missions", "Create", { Name = "Shiganshina", Object = "Skirmish" })
check(
	"invoke calls the GET RemoteFunction and returns its value",
	created == getParty and #getCalls == 1 and getCalls[1][1] == "S_Missions" and getCalls[1][2] == "Create"
		and getCalls[1][3].Name == "Shiganshina",
	tostring(created) .. " calls=" .. tostring(#getCalls)
)
getRemote.InvokeServer = function()
	error("server error")
end
check("invoke returns nil when the RemoteFunction errors", Remotes.invoke("S_Missions", "Start") == nil)
-- GET as a plain RemoteEvent: invoke fires GET and never POST.
local getFired = {}
local posted = {}
postRemote.FireServer = function(_, ...)
	table.insert(posted, table.pack(...))
end
getRemote.IsA = function(self, class)
	return class == "RemoteEvent"
end
getRemote.FireServer = function(_, ...)
	table.insert(getFired, table.pack(...))
end
Remotes.invoke("S_Missions", "Leave")
check(
	"invoke fires GET when it is a RemoteEvent instead of falling back to POST",
	#getFired == 1 and getFired[1][1] == "S_Missions" and getFired[1][2] == "Leave" and #posted == 0,
	tostring(#getFired) .. "/" .. tostring(#posted)
)
-- GET removed: invoke falls back to POST.
getRemote.Parent = nil
for index, child in ipairs(remotesFolder.Children) do
	if child == getRemote then
		table.remove(remotesFolder.Children, index)
		break
	end
end
Remotes.resolve(true)
Remotes.invoke("Attacks", "Slash")
check(
	"invoke falls back to the POST remote when GET is missing",
	#posted == 1 and posted[1][1] == "Attacks" and posted[1][2] == "Slash",
	tostring(#posted)
)
postRemote.FireServer = function() end

--------------------------------------------------------------------------------
-- Loader
--------------------------------------------------------------------------------

section("Loader")
local Loader = loadModule("../src/Loader")

local lines = {}
local function quiet(...)
	for index = 1, select("#", ...) do
		table.insert(lines, tostring((select(index, ...))))
	end
end

-- A stand in for the real script, it has to look like one because the
-- loader rejects anything that is not the script.
local function fakeSource(flag)
	return "-- TekkFarm\n-- " .. string.rep("x", 120) .. "\n" .. flag .. " = true\n"
end

-- The loader fetches over http first.
mockGame.HttpGet = function(_, url)
	if url == "https://example.test/aotr.lua" then
		return fakeSource("loadedFromUrl")
	end
	error("404")
end
local urlResult = Loader({ urls = { "https://example.test/aotr.lua" }, file = "missing.lua", log = quiet })
check("loader runs the source it fetched", urlResult.loaded == true and loadedFromUrl == true, tostring(urlResult.reason))
check("loader reports the origin", urlResult.source ~= nil)

-- Then it falls back to the local file.
loadedFromUrl = nil
filesApi.writefile("AOTR.lua", fakeSource("loadedFromFile"))
local fileResult = Loader({ urls = { "https://example.test/missing.lua" }, file = "AOTR.lua", log = quiet })
check("loader falls back to the local file", fileResult.loaded == true and loadedFromFile == true, tostring(fileResult.reason))

-- Without any source it gives up instead of throwing.
local emptyResult = Loader({ urls = {}, file = "does-not-exist.lua", log = quiet })
check("loader reports a missing source", emptyResult.loaded == false and emptyResult.reason == "no source")

-- A page that is not the script is rejected instead of being compiled.
filesApi.writefile("AOTR.lua", "<html><body>404 not found</body></html>")
local htmlResult = Loader({ urls = {}, file = "AOTR.lua", log = quiet })
check("loader rejects a page that is not the script", htmlResult.loaded == false and htmlResult.reason == "no source")

-- When game:HttpGet is patched the executor http client is used instead.
local requestedUrl = nil
request = function(options)
	requestedUrl = options and options.Url
	return { Body = fakeSource("loadedFromRequest"), StatusCode = 200 }
end
loadedFromRequest = nil
local requestResult = Loader({ urls = { "https://example.test/patched.lua" }, file = "missing.lua", log = quiet })
check("loader falls back to the executor http client", requestResult.loaded == true and loadedFromRequest == true, tostring(requestResult.reason))
check("the executor http client got the url", requestedUrl == "https://example.test/patched.lua", tostring(requestedUrl))
request = nil

-- A broken source is reported and does not crash the loader.
filesApi.writefile("AOTR.lua", "-- TekkFarm\n" .. string.rep("x", 120) .. "\nthis is not lua ===")
local brokenResult = Loader({ urls = {}, file = "AOTR.lua", log = quiet })
check("loader survives a broken source", brokenResult.loaded == false, tostring(brokenResult.reason))

-- The loader window stays until the suite closes it, so a failure is
-- never swallowed.
genv.AOTRLoaderUI = nil
local keepResult = Loader({ urls = { "https://example.test/aotr.lua" }, file = "missing.lua", log = quiet })
check("the loader exposes its window handle", genv.AOTRLoaderUI ~= nil)
check("the loader window is not closed on its own", genv.AOTRLoaderUI ~= nil)
if genv.AOTRLoaderUI and genv.AOTRLoaderUI.close then
	pcall(genv.AOTRLoaderUI.close)
end
genv.AOTRLoaderUI = nil

-- The double execution guard.
genv.AOTRSuite = { Running = true }
local guardResult = Loader({ urls = {}, file = "AOTR.lua", log = quiet })
check("loader refuses to run twice", guardResult.loaded == false and guardResult.reason == "already running")
genv.AOTRSuite = nil

--------------------------------------------------------------------------------
-- Diagnostics
--------------------------------------------------------------------------------

section("Diagnostics")
local Diagnostics = loadModule("../src/Diagnostics")({ Util = ctx.Util })
ctx.Diagnostics = Diagnostics

Diagnostics.set("executor", "Xeno")
Diagnostics.set("gameId", 4658598196)
Diagnostics.set("postRemote", true)
Diagnostics.error("something went wrong")
local report = Diagnostics.report()
check("report names the executor", report:find("Xeno", 1, true) ~= nil)
check("report names the game id", report:find("4658598196", 1, true) ~= nil)
check("report shows the remote state", report:find("POST remote: found", 1, true) ~= nil)
check("report lists the errors", report:find("something went wrong", 1, true) ~= nil)
check("errors are counted", #Diagnostics.state.errors == 1)

--------------------------------------------------------------------------------
-- The wiring of main.lua
--------------------------------------------------------------------------------

section("Wiring")
-- main.lua builds every module and puts it into the context. A module
-- that is referenced but never built is a factory function instead of a
-- table, which only fails at runtime inside the game.
local MODULES = {
	"Util",
	"Core",
	"Config",
	"Remotes",
	"Features/RemoteSpy",
	"GameUI",
	"Targets",
	"Stats",
	"Safety",
	"Webhook",
	"Features/Farm",
	"Features/Combat",
	"Features/Reload",
	"Features/Claim",
	"Features/Boosts",
	"Features/AutoStart",
	"Features/Waves",
	"Features/ShadowBan",
	"Features/CombatPro",
	"Features/RaidSolver",
	"Features/Shifter",
	"Features/Economy",
	"Features/AfkLoop",
	"Features/MacroRecorder",
	"Features/TaskSequencer",
	"Features/Stealth",
	"Features/Panic",
	"Features/Optimizer",
	"Features/Admin",
	"Watchdog",
	"Visuals",
	"Telemetry",
	"FallbackUI",
	"Diagnostics",
	"Hub",
}

local registry = {}
for _, name in ipairs(MODULES) do
	registry[name] = loadModule("../src/" .. name)
end

local wiringCtx = { state = {} }
wiringCtx.Util = registry.Util(wiringCtx)
wiringCtx.Core = registry.Core(wiringCtx)
wiringCtx.Rayfield = {}
for _, name in ipairs(MODULES) do
	if name ~= "Util" and name ~= "Core" then
		wiringCtx[name] = registry[name](wiringCtx)
	end
end

for _, name in ipairs(MODULES) do
	local value = wiringCtx[name]
	check(name .. " is a table, not a factory", type(value) == "table", type(value))
end

check("the context holds the built utilities", type(wiringCtx.Util.deepCopy) == "function")
check("the context holds the built config", type(wiringCtx.Config.Get) == "function")
check("the context holds the built remotes", type(wiringCtx.Remotes.post) == "function")
check("the context holds the built interface", type(wiringCtx.Hub.build) == "function")
check("the context holds the built diagnostics", type(wiringCtx.Diagnostics.report) == "function")

-- The utilities have to work when they are reached through the context.
local merged = wiringCtx.Util.deepMerge({ a = 1 }, { b = 2 })
check("the context utilities merge tables", merged.a == 1 and merged.b == 2)

--------------------------------------------------------------------------------
-- Gear Up lobby: the current game UI wraps buttons as <Name>/Interact
--------------------------------------------------------------------------------

section("Gear Up lobby")

local GUI_OBJECT_CLASSES = {
	Frame = true, TextLabel = true, TextButton = true, ImageLabel = true, ImageButton = true,
	CanvasGroup = true, ScrollingFrame = true, ViewportFrame = true, TextBox = true,
}

local function guiNode(className, name)
	local node = newInstance(className, name)
	local isGui = GUI_OBJECT_CLASSES[className] == true
	node.Visible = true
	node.Text = ""
	node.AbsolutePosition = { X = 0, Y = 0 }
	node.AbsoluteSize = { X = 100, Y = 30 }
	node.IsA = function(self, class)
		if class == "GuiObject" then
			return isGui
		elseif class == "GuiButton" then
			return className == "TextButton" or className == "ImageButton"
		end
		return className == class
	end
	return node
end

local function caption(parent, text)
	local label = guiNode("TextLabel", "Title")
	label.Text = text
	parent:AddChild(label)
	return label
end

-- The interface tree of the Gear Up lobby (place 14916516914), reduced
-- to the nodes Auto Start touches, in the layout of the live game:
--	Missions.Prompt.Selection.<Kind>.Interact
--	Missions.Missions.Main.Maps.Maps.<Map>_Missions/Icon
--	Missions.Missions.Main.Info.Main.Difficulty.Difficulties/<Name>
--	Missions.Missions.Main.Info.Main.Difficulty.{Forward,Backward}_Missions
--	Missions.Missions.Main.Info.Main.Buttons.Creation_Missions
--	Missions.Info.Main.Info.Difficulty/<Name>
--	Missions.Info.Main.Info.Main.Info_Buttons.{Left,Modify,Begin}
--	Missions.Info.Main.Info.Modifiers.Options/<Tag>/Interact
--	Missions.Info.Main.Info.Modifiers.Modifiers_Buttons.Modifiers_Return
local LOBBY_LADDER = { "Easy", "Normal", "Hard", "Severe", "Aberrant", "Freedom" }
local LOBBY_MODIFIERS = {
	"No Perks", "No Skills", "No Memories", "Nightmare", "Oddball", "Injury Prone", "Chronic Injuries",
	"Fog", "Glass Cannon", "Time Trial", "Fatigue", "Evolution", "Boring", "Simple", "Primitive",
}

local function newLobbyTree()
	local iface = guiNode("ScreenGui", "Interface")

	local title = guiNode("CanvasGroup", "Title_Screen")
	title.Visible = false
	iface:AddChild(title)

	local topbar = guiNode("Frame", "Topbar")
	iface:AddChild(topbar)
	local topMain = guiNode("Frame", "Main")
	topbar:AddChild(topMain)
	local categories = guiNode("Frame", "Categories")
	topMain:AddChild(categories)
	local questsTab = guiNode("Frame", "Quests")
	categories:AddChild(questsTab)
	local questsButton = guiNode("TextButton", "Interact")
	questsTab:AddChild(questsButton)
	caption(questsTab, "QUESTS")

	local gear = guiNode("Frame", "Gear_Up")
	iface:AddChild(gear)
	local mission = guiNode("Frame", "Mission")
	gear:AddChild(mission)
	local missionMain = guiNode("Frame", "Main")
	mission:AddChild(missionMain)
	local playButton = guiNode("TextButton", "Interact")
	missionMain:AddChild(playButton)
	caption(missionMain, "PLAY")

	local missionsRoot = guiNode("Folder", "Missions")
	iface:AddChild(missionsRoot)

	local prompt = guiNode("CanvasGroup", "Prompt")
	prompt.Visible = false
	missionsRoot:AddChild(prompt)
	local selection = guiNode("Frame", "Selection")
	prompt:AddChild(selection)
	local promptButtons = {}
	for _, kind in ipairs({ "Missions", "Raids", "Waves", "Join" }) do
		local entry = guiNode("CanvasGroup", kind)
		selection:AddChild(entry)
		local button = guiNode("TextButton", "Interact")
		entry:AddChild(button)
		local inner = guiNode("Frame", "Inner")
		entry:AddChild(inner)
		caption(inner, string.upper(kind))
		promptButtons[kind] = button
	end

	-- Map screen (Missions.Missions): map tiles, difficulty arrows and the
	-- CREATE button. CREATE is only visible while the shown difficulty is
	-- unlocked for the profile.
	local missionsScreen = guiNode("CanvasGroup", "Missions")
	missionsScreen.Visible = false
	missionsRoot:AddChild(missionsScreen)
	local screenMain = guiNode("Frame", "Main")
	missionsScreen:AddChild(screenMain)
	local maps = guiNode("Frame", "Maps")
	screenMain:AddChild(maps)
	local mapList = guiNode("ScrollingFrame", "Maps")
	maps:AddChild(mapList)
	local mapIcons = {}
	for _, mapName in ipairs({ "Shiganshina", "Trost" }) do
		local tile = guiNode("Frame", mapName .. "_Missions")
		mapList:AddChild(tile)
		local icon = guiNode("ImageButton", "Icon")
		tile:AddChild(icon)
		local tileTitle = guiNode("TextLabel", "Title")
		tileTitle.Text = string.upper(mapName)
		icon:AddChild(tileTitle)
		mapIcons[mapName] = icon
	end
	local screenInfo = guiNode("Frame", "Info")
	screenMain:AddChild(screenInfo)
	local screenIcon = guiNode("ImageLabel", "Icon")
	screenInfo:AddChild(screenIcon)
	local screenMap = guiNode("TextLabel", "Map")
	screenMap.Text = "???"
	screenInfo:AddChild(screenMap)
	local screenInfoMain = guiNode("CanvasGroup", "Main")
	screenInfo:AddChild(screenInfoMain)
	caption(screenInfoMain, "REWARDS")
	caption(screenInfoMain, "DIFFICULTY")
	local difficultyBox = guiNode("Frame", "Difficulty")
	screenInfoMain:AddChild(difficultyBox)
	local difficultyLabels = guiNode("Frame", "Difficulties")
	difficultyBox:AddChild(difficultyLabels)
	local mapDifficultyLabels = {}
	for _, name in ipairs(LOBBY_LADDER) do
		local label = guiNode("TextLabel", name)
		label.Text = string.upper(name)
		label.Visible = name == "Easy"
		difficultyLabels:AddChild(label)
		mapDifficultyLabels[name] = label
	end
	local backwardButton = guiNode("TextButton", "Backward_Missions")
	difficultyBox:AddChild(backwardButton)
	local forwardButton = guiNode("TextButton", "Forward_Missions")
	difficultyBox:AddChild(forwardButton)
	local createBox = guiNode("Frame", "Buttons")
	screenInfoMain:AddChild(createBox)
	local backButton = guiNode("TextButton", "Back_Missions")
	caption(backButton, "BACK")
	createBox:AddChild(backButton)
	local objectivesButton = guiNode("TextButton", "Objectives_Missions")
	caption(objectivesButton, "OBJECTIVES")
	createBox:AddChild(objectivesButton)
	local createButton = guiNode("TextButton", "Creation_Missions")
	caption(createButton, "CREATE")
	createButton.Visible = false
	createBox:AddChild(createButton)
	local items = guiNode("ScrollingFrame", "Items")
	screenInfoMain:AddChild(items)

	-- Info screen (Missions.Info): the created party with its modifiers
	-- panel and the START button.
	local info = guiNode("CanvasGroup", "Info")
	info.Visible = false
	missionsRoot:AddChild(info)
	local infoMain = guiNode("Frame", "Main")
	info:AddChild(infoMain)
	local infoInfo = guiNode("Frame", "Info")
	infoMain:AddChild(infoInfo)
	local infoIcon = guiNode("ImageLabel", "Icon")
	infoInfo:AddChild(infoIcon)
	local infoDifficulty = guiNode("Frame", "Difficulty")
	infoInfo:AddChild(infoDifficulty)
	for _, name in ipairs(LOBBY_LADDER) do
		local label = guiNode("TextLabel", name)
		label.Text = string.upper(name)
		label.Visible = name == "Easy"
		infoDifficulty:AddChild(label)
	end
	local infoMap = guiNode("TextLabel", "Map")
	infoMap.Text = "SHIGANSHINA"
	infoInfo:AddChild(infoMap)
	local infoClose = guiNode("ImageButton", "Info_Close")
	infoInfo:AddChild(infoClose)
	local infoInner = guiNode("CanvasGroup", "Main")
	infoInfo:AddChild(infoInner)
	local players = guiNode("ScrollingFrame", "Players")
	infoInner:AddChild(players)
	caption(infoInner, "PLAYERS: 1 / 5")
	local infoButtons = guiNode("Frame", "Info_Buttons")
	infoInner:AddChild(infoButtons)
	local leaveButton = guiNode("TextButton", "Left")
	caption(leaveButton, "LEAVE")
	infoButtons:AddChild(leaveButton)
	local modifyButton = guiNode("TextButton", "Modify")
	caption(modifyButton, "MODIFIERS")
	infoButtons:AddChild(modifyButton)
	local beginButton = guiNode("TextButton", "Begin")
	caption(beginButton, "START")
	beginButton.Visible = false
	infoButtons:AddChild(beginButton)
	local modifiers = guiNode("CanvasGroup", "Modifiers")
	modifiers.Visible = false
	infoInfo:AddChild(modifiers)
	local options = guiNode("ScrollingFrame", "Options")
	modifiers:AddChild(options)
	local optionButtons = {}
	for _, tag in ipairs(LOBBY_MODIFIERS) do
		local option = guiNode("Frame", tag)
		options:AddChild(option)
		local title = guiNode("TextLabel", "Title")
		title.Text = string.upper(tag)
		option:AddChild(title)
		local interact = guiNode("TextButton", "Interact")
		option:AddChild(interact)
		optionButtons[tag] = interact
	end
	caption(modifiers, "MODIFIERS")
	local modifiersBox = guiNode("Frame", "Modifiers_Buttons")
	modifiers:AddChild(modifiersBox)
	local modifiersReturn = guiNode("TextButton", "Modifiers_Return")
	caption(modifiersReturn, "BACK")
	modifiersBox:AddChild(modifiersReturn)

	return {
		iface = iface,
		questsButton = questsButton,
		playButton = playButton,
		prompt = prompt,
		promptButtons = promptButtons,
		missionsScreen = missionsScreen,
		mapIcons = mapIcons,
		mapDifficultyLabels = mapDifficultyLabels,
		forwardButton = forwardButton,
		backwardButton = backwardButton,
		createButton = createButton,
		info = info,
		leaveButton = leaveButton,
		modifyButton = modifyButton,
		modifiers = modifiers,
		optionButtons = optionButtons,
		modifiersReturn = modifiersReturn,
		beginButton = beginButton,
	}
end

-- Plays the mission screens the way the live game does: the PLAY tile opens
-- the prompt, a map tile selects the map and shows the best difficulty of
-- the profile (`unlockedUpTo` is the last unlocked rung of LOBBY_LADDER),
-- the arrows step through the ladder and CREATE is only visible while the
-- shown difficulty is unlocked. Returns a click handler for `clickSim`.
local function lobbySimulator(tree, unlockedUpTo, options)
	local settings = options or {}
	local state = { difficulty = nil, selectedMap = nil, log = {}, modifiers = {} }
	local unlocked = {}
	for index, name in ipairs(LOBBY_LADDER) do
		unlocked[name] = index <= unlockedUpTo
	end
	local function refresh()
		for _, name in ipairs(LOBBY_LADDER) do
			tree.mapDifficultyLabels[name].Visible = name == state.difficulty
		end
		local index = nil
		for position, name in ipairs(LOBBY_LADDER) do
			if name == state.difficulty then
				index = position
				break
			end
		end
		-- Freedom needs Prestige 3+, which this profile never has, so the
		-- forward arrow does not go past Aberrant.
		tree.forwardButton.Visible = index ~= nil and LOBBY_LADDER[index + 1] ~= nil and LOBBY_LADDER[index + 1] ~= "Freedom"
		tree.backwardButton.Visible = index ~= nil and LOBBY_LADDER[index - 1] ~= nil
		tree.createButton.Visible = state.selectedMap ~= nil and unlocked[state.difficulty] == true
	end
	local function bestUnlocked()
		local best = LOBBY_LADDER[1]
		for _, name in ipairs(LOBBY_LADDER) do
			if unlocked[name] then
				best = name
			end
		end
		return best
	end
	return function(node)
		if node == tree.playButton then
			if settings.deadTile ~= true then
				tree.prompt.Visible = true
				table.insert(state.log, "play")
			end
		elseif node == tree.promptButtons.Missions then
			tree.prompt.Visible = false
			tree.missionsScreen.Visible = true
			table.insert(state.log, "missions-entry")
		elseif node == tree.mapIcons.Shiganshina or node == tree.mapIcons.Trost then
			state.selectedMap = node.Parent.Name:gsub("_Missions$", "")
			state.difficulty = bestUnlocked()
			refresh()
			table.insert(state.log, "map:" .. state.selectedMap)
		elseif node == tree.forwardButton then
			if tree.forwardButton.Visible then
				for position, name in ipairs(LOBBY_LADDER) do
					if name == state.difficulty then
						state.difficulty = LOBBY_LADDER[position + 1]
						break
					end
				end
				refresh()
				table.insert(state.log, "forward")
			end
		elseif node == tree.backwardButton then
			if tree.backwardButton.Visible then
				for position, name in ipairs(LOBBY_LADDER) do
					if name == state.difficulty then
						state.difficulty = LOBBY_LADDER[position - 1]
						break
					end
				end
				refresh()
				table.insert(state.log, "backward")
			end
		elseif node == tree.createButton then
			tree.missionsScreen.Visible = false
			tree.info.Visible = true
			tree.beginButton.Visible = true
			table.insert(state.log, "create")
		elseif node == tree.modifyButton then
			tree.modifiers.Visible = true
			table.insert(state.log, "modifier-open")
		elseif node == tree.modifiersReturn then
			tree.modifiers.Visible = false
			table.insert(state.log, "modifier-close")
		elseif node == tree.beginButton then
			table.insert(state.log, "begin")
		else
			for tag, button in pairs(tree.optionButtons) do
				if node == button then
					state.modifiers[tag] = not state.modifiers[tag]
					table.insert(state.log, "modifier:" .. tag)
				end
			end
		end
	end, state
end

-- The title screen (place 13379208636): slot picker, then the main menu.
local function newTitleTree()
	local iface = guiNode("ScreenGui", "Interface")
	local title = guiNode("CanvasGroup", "Title_Screen")
	iface:AddChild(title)
	local slots = guiNode("Frame", "Slots")
	title:AddChild(slots)
	local selectButtons = {}
	for _, key in ipairs({ "A", "B", "C" }) do
		local entry = guiNode("Frame", key)
		slots:AddChild(entry)
		caption(entry, "SLOT " .. key)
		local button = guiNode("TextButton", "Select_" .. key)
		button.Visible = key == "A"
		entry:AddChild(button)
		selectButtons[key] = button
	end
	local buttons = guiNode("CanvasGroup", "Buttons")
	buttons.Visible = false
	title:AddChild(buttons)
	local playEntry = guiNode("Frame", "Play")
	buttons:AddChild(playEntry)
	local playButton = guiNode("TextButton", "Interact")
	playEntry:AddChild(playButton)
	caption(playEntry, "PLAY")
	return { iface = iface, title = title, slots = slots, selectButtons = selectButtons, buttons = buttons, playButton = playButton }
end

local uiCtx = { state = {} }
uiCtx.Util = loadModule("../src/Util.lua")(uiCtx)
uiCtx.GameUI = loadModule("../src/GameUI.lua")(uiCtx)
local clickedNodes = {}
local clickSim = nil
uiCtx.Util.click = function(node, yOffset)
	table.insert(clickedNodes, node)
	if clickSim then
		clickSim(node)
	end
	return true
end
local uiSettings = {
	AutoStart = true, Kaitun = false, AutoStartType = "Missions", AutoStartMap = "Shiganshina",
	AutoStartDifficulty = "Hard", AutoStartModifiers = {}, AutoSelectSlot = true, Slot = "A",
	PlayBoostedMap = false, LobbyPreset = "Custom",
}
uiCtx.Config = {
	Get = function()
		return uiSettings
	end,
	DIFFICULTIES = { { name = "Normal" }, { name = "Hard" }, { name = "Hardest (w/ Freedom)" } },
}
uiCtx.Safety = { inMission = function()
	return false
end }

local function useTree(iface)
	local pg = mockPlayer:FindFirstChildOfClass("PlayerGui")
	if not pg then
		pg = newInstance("PlayerGui", "PlayerGui")
		mockPlayer:AddChild(pg)
	end
	pg.Children = { iface }
	iface.Parent = pg
end

local lobby = newLobbyTree()
useTree(lobby.iface)
local gui = uiCtx.GameUI

local playMatches = gui.findClickables(lobby.iface, { "play" }, true)
check("the PLAY tile is found by its caption", #playMatches == 1 and playMatches[1] == lobby.playButton, tostring(#playMatches))
check("the quests tab is found by its name", gui.findVisible({ "quests" }, lobby.iface) == lobby.questsButton)
local mapMatches = gui.findClickables(gui.find("Missions.Missions.Main.Maps.Maps"), { "Shiganshina" }, false)
check("map tiles are found through their Icon button", #mapMatches == 1 and mapMatches[1] == lobby.mapIcons.Shiganshina, tostring(#mapMatches))
clickedNodes = {}
check("opening Missions in the lobby presses the PLAY tile", gui.openMenu("Missions") == true and clickedNodes[1] == lobby.playButton)

clickedNodes = {}
local title = newTitleTree()
useTree(title.iface)
check("the slot picker falls back to an unlocked slot", gui.selectSlot("B") == true and clickedNodes[1] == title.selectButtons.A)
local slotMatches = gui.findClickables(title.iface, { "Select_A" }, true)
check("slot buttons are found by name", #slotMatches == 1 and slotMatches[1] == title.selectButtons.A, tostring(#slotMatches))

-- Auto Start walks the live lobby screens: PLAY tile, MISSIONS entry,
-- map Icon, difficulty arrows (forward to the wanted rung, then back while
-- the profile has it locked), CREATE, MODIFIERS (open, toggle, close) and
-- START. The profile here only has Easy unlocked.
local simState
clickSim, simState = lobbySimulator(lobby, 1)
useTree(lobby.iface)
uiSettings.AutoStartModifiers = { "Fog", "No Talents", "Nightmare" }
local lobbyStart = loadModule("../src/Features/AutoStart.lua")(uiCtx)
local started = lobbyStart.startMission(uiSettings)
local expectedLog = {
	"play", "missions-entry", "map:Shiganshina", "forward", "forward", "backward", "backward",
	"create", "modifier-open", "modifier:Fog", "modifier:Nightmare", "modifier-close", "begin",
}
local orderOk = #simState.log == #expectedLog
if orderOk then
	for index, value in ipairs(expectedLog) do
		if simState.log[index] ~= value then
			orderOk = false
		end
	end
end
check(
	"Auto Start walks the Gear Up lobby to START and steps back from a locked difficulty",
	started == true and orderOk and simState.difficulty == "Easy" and simState.modifiers.Fog == true and simState.modifiers.Nightmare == true,
	table.concat(simState.log, " > ") .. " err=" .. tostring(lobbyStart.state.lastError)
)
check(
	"Auto Start skips modifier names the panel does not offer",
	simState.modifiers["No Talents"] == nil and simState.log[#simState.log] == "begin",
	table.concat(simState.log, ",")
)

-- With the wanted difficulty unlocked the walk goes straight there and does
-- not step back.
local openTree = newLobbyTree()
local openSim, openState = lobbySimulator(openTree, 3)
clickSim = openSim
useTree(openTree.iface)
uiSettings.AutoStartModifiers = {}
local openStart = loadModule("../src/Features/AutoStart.lua")(uiCtx)
local openOk = openStart.startMission(uiSettings)
local openExpected = { "play", "missions-entry", "map:Shiganshina", "create", "begin" }
local openOrder = #openState.log == #openExpected
if openOrder then
	for index, value in ipairs(openExpected) do
		if openState.log[index] ~= value then
			openOrder = false
		end
	end
end
check(
	"Auto Start keeps an unlocked difficulty and creates without stepping back",
	openOk == true and openOrder and openState.difficulty == "Hard",
	table.concat(openState.log, " > ") .. " err=" .. tostring(openStart.state.lastError)
)

-- A difficulty above the top rung: "Hardest (w/ Freedom)" maps to Freedom on
-- the ladder (blocked here without Prestige 3+), so the walk steps back to
-- the highest unlocked rung.
uiSettings.AutoStartDifficulty = "Hardest (w/ Freedom)"
local topTree = newLobbyTree()
local topSim, topState = lobbySimulator(topTree, 2)
clickSim = topSim
useTree(topTree.iface)
local topStart = loadModule("../src/Features/AutoStart.lua")(uiCtx)
local topOk = topStart.startMission(uiSettings)
check(
	"Auto Start maps Hardest (w/ Freedom) to the top rung and steps back when it is locked",
	topOk == true and topState.difficulty == "Normal" and topState.log[#topState.log] == "begin",
	table.concat(topState.log, " > ") .. " err=" .. tostring(topStart.state.lastError)
)
uiSettings.AutoStartDifficulty = "Hard"

-- Without a reaction to the PLAY tile (no click handler) and without a
-- server route Auto Start reports the lobby.
clickSim = nil
uiCtx.Remotes = nil
local deadTree = newLobbyTree()
useTree(deadTree.iface)
local blockedStart = loadModule("../src/Features/AutoStart.lua")(uiCtx)
local blockedOk = blockedStart.startMission(uiSettings)
check(
	"Auto Start reports the lobby when the prompt does not open",
	blockedOk == false and blockedStart.state.lastError == "mission map did not open",
	tostring(blockedStart.state.lastError)
)

-- The PLAY tile reports no click handlers: the server route creates the
-- mission with the game's own API on the GET remote, lowers a refused
-- difficulty and starts the session.
local serverCalls = {}
local serverUnlocked = { Easy = true }
uiCtx.Remotes = {
	invoke = function(...)
		local args = table.pack(...)
		table.insert(serverCalls, { feature = args[1], action = args[2], map = args[3] })
		if args[2] == "Create" then
			if serverUnlocked[args[3].Difficulty] then
				return newInstance("StringValue", args[3].Name)
			end
			return nil
		elseif args[2] == "Start" then
			return "job-1"
		end
		return nil
	end,
}
local deadSim = lobbySimulator(deadTree, 1, { deadTile = true })
clickSim = deadSim
uiSettings.AutoStartModifiers = { "Fog", "No Talents", "Nightmare" }
local serverStart = loadModule("../src/Features/AutoStart.lua")(uiCtx)
local serverOk = serverStart.startMission(uiSettings)
local creates = {}
local modifies = {}
local starts = 0
for _, call in ipairs(serverCalls) do
	if call.feature == "S_Missions" and call.action == "Create" then
		table.insert(creates, call.map)
	elseif call.feature == "S_Missions" and call.action == "Modify" then
		table.insert(modifies, call.map)
	elseif call.feature == "S_Missions" and call.action == "Start" then
		starts = starts + 1
	end
end
local lastCreate = creates[#creates]
check(
	"Auto Start starts the mission on the server when the PLAY tile has no handler",
	serverOk == true and serverStart.state.lastError == nil and starts == 1,
	tostring(serverOk) .. " " .. tostring(serverStart.state.lastError) .. " calls=" .. #serverCalls
)
check(
	"the server route steps down refused difficulties to the unlocked one",
	#creates == 3 and creates[1].Difficulty == "Hard" and creates[2].Difficulty == "Normal"
		and lastCreate.Difficulty == "Easy" and lastCreate.Name == "Shiganshina"
		and lastCreate.Objective == "Skirmish" and lastCreate.Type == "Missions",
	tostring(lastCreate and lastCreate.Difficulty) .. " n=" .. tostring(#creates)
)
check(
	"the server route sends every configured modifier after CREATE",
	#modifies == 3 and modifies[1] == "Fog" and modifies[2] == "No Talents" and modifies[3] == "Nightmare",
	table.concat(modifies, ",")
)

-- The lobby walk created a party before a later screen failed (or an old
-- party is still open): the server route leaves it first, because CREATE is
-- refused while the player is in a party.
local partyFolder = newInstance("Folder", "Missions")
services.ReplicatedStorage:AddChild(partyFolder)
local oldParty = newInstance("StringValue", "Shiganshina")
partyFolder:AddChild(oldParty)
local oldLeader = newInstance("StringValue", "Leader")
oldLeader.Value = "Tester"
oldParty:AddChild(oldLeader)
local leaveCount = 0
local baseInvoke = uiCtx.Remotes.invoke
uiCtx.Remotes.invoke = function(...)
	local args = table.pack(...)
	if args[1] == "S_Missions" and args[2] == "Leave" then
		leaveCount = leaveCount + 1
		for index, child in ipairs(partyFolder.Children) do
			if child == oldParty then
				table.remove(partyFolder.Children, index)
				break
			end
		end
		return nil
	end
	return baseInvoke(...)
end
serverCalls = {}
uiSettings.AutoStartModifiers = {}
local leaveStart = loadModule("../src/Features/AutoStart.lua")(uiCtx)
local leaveOk = leaveStart.startMission(uiSettings)
check(
	"Auto Start leaves a party from the lobby walk before the server creates the mission",
	leaveOk == true and leaveCount == 1,
	tostring(leaveOk) .. " leaves=" .. tostring(leaveCount) .. " err=" .. tostring(leaveStart.state.lastError)
)
partyFolder.Parent = nil
for index, child in ipairs(services.ReplicatedStorage.Children) do
	if child == partyFolder then
		table.remove(services.ReplicatedStorage.Children, index)
		break
	end
end
uiCtx.Remotes.invoke = baseInvoke

-- The configured objective is sent when the map offers it; an objective the
-- map does not offer (Chill Mission asks for "Clear" on Trost) falls back
-- to Skirmish.
local function firstCreateMap(calls)
	for _, call in ipairs(calls) do
		if call.feature == "S_Missions" and call.action == "Create" then
			return call.map
		end
	end
	return nil
end
serverCalls = {}
uiSettings.AutoStartObjective = "Breach"
uiSettings.AutoStartModifiers = {}
local breachStart = loadModule("../src/Features/AutoStart.lua")(uiCtx)
local breachOk = breachStart.startMission(uiSettings)
local breachMap = firstCreateMap(serverCalls)
check(
	"the server route sends the configured objective when the map offers it",
	breachOk == true and breachMap ~= nil and breachMap.Objective == "Breach",
	tostring(breachMap and breachMap.Objective) .. " err=" .. tostring(breachStart.state.lastError)
)
serverCalls = {}
uiSettings.AutoStartObjective = "Clear"
local clearStart = loadModule("../src/Features/AutoStart.lua")(uiCtx)
local clearOk = clearStart.startMission(uiSettings)
local clearMap = firstCreateMap(serverCalls)
check(
	"the server route falls back to Skirmish for an objective the map does not offer",
	clearOk == true and clearMap ~= nil and clearMap.Objective == "Skirmish",
	tostring(clearMap and clearMap.Objective) .. " err=" .. tostring(clearStart.state.lastError)
)
-- "Hardest (w/ Freedom)" is not on the ladder: the server route asks for
-- Freedom first and then steps down.
serverCalls = {}
uiSettings.AutoStartObjective = "Breach"
uiSettings.AutoStartDifficulty = "Hardest (w/ Freedom)"
local freedomStart = loadModule("../src/Features/AutoStart.lua")(uiCtx)
local freedomOk = freedomStart.startMission(uiSettings)
local freedomMap = firstCreateMap(serverCalls)
check(
	"the server route asks the top rung Freedom for Hardest (w/ Freedom)",
	freedomOk == true and freedomMap ~= nil and freedomMap.Difficulty == "Freedom",
	tostring(freedomMap and freedomMap.Difficulty) .. " err=" .. tostring(freedomStart.state.lastError)
)

-- The server refuses every difficulty: the error names both routes.
clickSim = nil
uiCtx.Remotes = {
	invoke = function()
		return nil
	end,
}
uiSettings.AutoStartDifficulty = "Hard"
local refuseTree = newLobbyTree()
useTree(refuseTree.iface)
local refuseStart = loadModule("../src/Features/AutoStart.lua")(uiCtx)
local refuseOk = refuseStart.startMission(uiSettings)
check(
	"Auto Start reports both routes when the server refuses to create the mission",
	refuseOk == false and refuseStart.state.lastError == "mission map did not open (server: the server did not create the mission)",
	tostring(refuseStart.state.lastError)
)
uiCtx.Remotes = nil
uiSettings.AutoStartModifiers = {}
uiSettings.AutoStartObjective = "Breach"

-- Update on the title screen: slot first, then PLAY on the main menu.
uiSettings.Slot = "B"
local titleTree = newTitleTree()
useTree(titleTree.iface)
clickedNodes = {}
clickSim = function(node)
	if node == titleTree.selectButtons.A then
		titleTree.slots.Visible = false
		titleTree.buttons.Visible = true
	end
end
local titleStart = loadModule("../src/Features/AutoStart.lua")(uiCtx)
titleStart.state.lastRun = -1000
titleStart.update()
check("Auto Start picks an unlocked slot on the title screen", clickedNodes[1] == titleTree.selectButtons.A and titleStart.state.lastError == nil, tostring(titleStart.state.lastError))
clickedNodes = {}
local menuStart = loadModule("../src/Features/AutoStart.lua")(uiCtx)
menuStart.state.lastRun = -1000
menuStart.update()
check("Auto Start presses PLAY on the title menu", clickedNodes[1] == titleTree.playButton, tostring(clickedNodes[1] and clickedNodes[1].Name))
-- A title screen that shows the slot row and the menu together, and does
-- not react to the pick: PLAY is tried and the stall is reported.
clickSim = nil
local stuckTree = newTitleTree()
stuckTree.buttons.Visible = true
useTree(stuckTree.iface)
clickedNodes = {}
local stuckStart = loadModule("../src/Features/AutoStart.lua")(uiCtx)
stuckStart.state.lastRun = -1000
stuckStart.update()
check(
	"Auto Start tries PLAY next to the slot row and reports a stuck title screen",
	clickedNodes[1] == stuckTree.selectButtons.A and clickedNodes[2] == stuckTree.playButton and stuckStart.state.lastError == "title screen did not advance",
	tostring(#clickedNodes) .. " " .. tostring(stuckStart.state.lastError)
)
uiSettings.Slot = "A"

--------------------------------------------------------------------------------
-- The real bundle under a mock of the Roblox api
--------------------------------------------------------------------------------

section("The bundle")
local mock = loadModule("../tools/robloxmock")()

-- The mock replaces the simple stubs of the other sections.
game = mock.game
workspace = mock.Workspace
Instance = mock.Instance
Enum = mock.Enum
UDim = mock.UDim
UDim2 = mock.UDim2
Vector2 = mock.Vector2
Vector3 = mock.Vector3
CFrame = mock.CFrame
Color3 = mock.Color3
task = mock.task
TweenInfo = mock.TweenInfo
gethui = function()
	return mock.CoreGui
end
typeof = function(value)
	if type(value) == "table" and rawget(value, "__typename") then
		return rawget(value, "__typename")
	end
	return type(value)
end

local bundle = require("../dist/AOTR.mod")
for name, factory in pairs(bundle) do
	if type(factory) == "function" then
		setfenv(factory, getfenv(0))
	end
end
check("the bundle exposes every module", type(bundle.main) == "function")
check("the bundle knows the interface library", bundle.Rayfield == nil or type(bundle.Rayfield) == "table")

local bootOk, bootError = pcall(bundle.main, bundle)
check("the bundle boots without an error", bootOk == true, tostring(bootError))

-- The interface has to be on the screen after the boot.
local gui = mock.CoreGui:FindFirstChild("AOTRSuiteUI")
check("the interface was created", gui ~= nil)
if gui then
	local buttons = 0
	for _, child in ipairs(gui:GetDescendants()) do
		if child:IsA("TextButton") then
			buttons = buttons + 1
		end
	end
	check("the interface has buttons", buttons > 10, tostring(buttons))
	local hasDiagnostics = false
	for _, child in ipairs(gui:GetDescendants()) do
		if child:IsA("TextButton") and child.Text == "Diagnostics" then
			hasDiagnostics = true
		end
	end
				check("the diagnostics tab is there", hasDiagnostics)
		local hasExport = false
		local hasPreset = false
		for _, child in ipairs(gui:GetDescendants()) do
			if child:IsA("TextButton") and child.Text == "Export report" then
				hasExport = true
			end
			if child:IsA("TextButton") and tostring(child.Text):find("Preset:", 1, true) == 1 then
				hasPreset = true
			end
		end
		check("the export report button is in the interface", hasExport)
		check("the preset buttons are in the interface", hasPreset)
	end

-- The suite reports what it found.
local suite = genv.AOTRSuite
check("the suite is running", suite ~= nil and suite.Running == true)
if suite and suite.Diagnostics then
	local report = suite.Diagnostics.report()
	check("the report names the interface", report:find("interface:", 1, true) ~= nil)
	check("the report has no errors", report:find("errors:", 1, true) == nil, report)
end

-- The loops of the suite run once, an error in them is a real error.
local problems = mock.runSpawned()
check("the loops of the suite run without an error", #problems == 0, table.concat(problems, " | "))

-- The build without the Rayfield interface has to work as well.
local standalone = require("../dist/AOTR-standalone.mod")
for name, factory in pairs(standalone) do
	if type(factory) == "function" then
		setfenv(factory, getfenv(0))
	end
end
-- The standalone build is booted for real in its own section after the
-- first suites stop, so the single instance guard cannot hide a failed boot.
check("the standalone build has no Rayfield", standalone.Rayfield == nil)
check("the standalone build exposes main", type(standalone.main) == "function")

--------------------------------------------------------------------------------
-- End to end: the running bundle with a live titan under the mock
--------------------------------------------------------------------------------

section("End to end")

local function makePart(name, position)
	local part = mock.Instance.new("BasePart", name)
	part.Name = name
	part.Position = position
	part.CFrame = mock.CFrame.new(position)
	part.AssemblyLinearVelocity = mock.Vector3.new(0, 0, 0)
	part.Velocity = mock.Vector3.new(0, 0, 0)
	part.CanCollide = true
	part.Transparency = 0
	part.Anchored = false
	return part
end

local function makeTitan(name, position)
	local model = mock.Instance.new("Model", name)
	local hitboxes = mock.Instance.new("Folder", "Hitboxes")
	local hit = mock.Instance.new("Folder", "Hit")
	local nape = makePart("Nape", position)
	local humanoid = mock.Instance.new("Humanoid", "Humanoid")
	humanoid.Health = 100
	humanoid.MaxHealth = 100
	humanoid.PlatformStand = false
	local rootPart = makePart("HumanoidRootPart", position)
	nape.Parent = hit
	hit.Parent = hitboxes
	hitboxes.Parent = model
	humanoid.Parent = model
	rootPart.Parent = model
	model.Parent = mock.Workspace:FindFirstChild("Titans")
	return model, nape, humanoid, rootPart
end

-- The remotes the game exposes.
local assets = mock.Instance.new("Folder", "Assets")
local remotesFolder = mock.Instance.new("Folder", "Remotes")
local postCalls = {}
local postRemote = mock.Instance.new("RemoteEvent", "POST")
postRemote.Name = "POST"
postRemote.FireServer = function(_, ...)
	table.insert(postCalls, table.pack(...))
end
local getRemote = mock.Instance.new("RemoteFunction", "GET")
getRemote.Name = "GET"
getRemote.InvokeServer = function(_, ...)
	return nil
end
postRemote.Parent = remotesFolder
getRemote.Parent = remotesFolder
remotesFolder.Parent = assets
assets.Parent = mock.ReplicatedStorage

-- Player character with a humanoid and a root part.
local localPlayer = mock.services.Players.LocalPlayer
local character = localPlayer.Character
local charRoot = character:FindFirstChild("HumanoidRootPart")
charRoot.Position = mock.Vector3.new(0, 0, 0)
charRoot.CFrame = mock.CFrame.new(0, 0, 0)
charRoot.AssemblyLinearVelocity = mock.Vector3.new(0, 0, 0)
local charHumanoid = mock.Instance.new("Humanoid", "Humanoid")
charHumanoid.Name = "Humanoid"
charHumanoid.Health = 100
charHumanoid.MaxHealth = 100
charHumanoid.PlatformStand = false
charHumanoid.Parent = character

-- A normal titan near the player.
local titansFolder = mock.Instance.new("Folder", "Titans")
titansFolder.Name = "Titans"
titansFolder.Parent = mock.Workspace
local titan, nape = makeTitan("Titan", mock.Vector3.new(0, 5, 0))

local suite = genv.AOTRSuite
local settings = suite.Config.Get()
settings.AutoFarm = true
settings.CombatEngine = "Nape Orbit"
settings.AutoReload = false
settings.AutoRefill = false
settings.MultiHit = 1
settings.BossDamage = 0
settings.AutoCrit = false
settings.AutoDodge = false
settings.TargetPriority = "Closest"
settings.FarmMethod = "Blade"

local heartbeat = mock.services.RunService.Heartbeat
suite.Diagnostics.clear(true)
mock.waits = 0
pcall(function()
	heartbeat:Fire(0.016)
	heartbeat:Fire(0.016)
end)

local sawSlash, sawHitbox, sawSpear = false, false, false
for _, call in ipairs(postCalls) do
	if call[1] == "Attacks" and call[2] == "Slash" then
		sawSlash = true
	elseif call[1] == "Hitboxes" and call[2] == "Register" and call[3] == nape then
		sawHitbox = true
	elseif call[1] == "Attacks" and call[2] == "Spears" then
		sawSpear = true
	end
end
check("the bundle fires Slash on a live titan", sawSlash)
check("the bundle registers the live nape hitbox", sawHitbox)
check("the bundle fires spears at the titan", sawSpear)
check("the combat engine entered the nape orbit mode", suite.Ctx.CombatPro.state.mode == "Nape Orbit", tostring(suite.Ctx.CombatPro.state.mode))
check("the combat engine is active", suite.Ctx.CombatPro.state.active == true)

local reportAfterFight = suite.Diagnostics.report()
check("the fight loop records no errors", reportAfterFight:find("errors:", 1, true) == nil, reportAfterFight)

-- Nape extender: a titan nape with a Weld child must not throw, the weld
-- is removed and the hitbox is grown.
nape.Size = mock.Vector3.new(4, 4, 4)
local weldChild = mock.Instance.new("Weld", "Nape")
weldChild.Parent = nape
settings.NapeExtend = true
local napeExtendOk, napeExtendErr = pcall(suite.Ctx.Farm.extendNapes)
settings.NapeExtend = false
check("the nape extender removes the weld without an error", napeExtendOk == true and weldChild.Parent == nil, tostring(napeExtendErr))
check("the nape extender grows the nape hitbox", nape.Size.X >= 12 and nape.Size.Y >= 12 and nape.Size.Z >= 12, tostring(nape.Size.X))

-- Kaitun Loop runs the combat engine and the farm while Auto Farm is off.
settings.AutoFarm = false
settings.Kaitun = true
charRoot.AssemblyLinearVelocity = mock.Vector3.new(0, 0, 0)
heartbeat:Fire(0.016)
settings.Kaitun = false
local kaitunVelocity = charRoot.AssemblyLinearVelocity
check("Kaitun Loop runs the combat engine while Auto Farm is off", suite.Ctx.CombatPro.state.active == true, tostring(suite.Ctx.CombatPro.state.active) .. " last=" .. tostring(suite.Ctx.CombatPro.state.lastAction))
check("Kaitun Loop steers the character while Auto Farm is off", kaitunVelocity ~= nil and (kaitunVelocity.X ~= 0 or kaitunVelocity.Y ~= 0 or kaitunVelocity.Z ~= 0), tostring(kaitunVelocity and kaitunVelocity.X))
settings.AutoFarm = true

-- Smart targeting prefers a boss over a closer normal titan.
local bossModel, bossNape = makeTitan("Colossal Boss", mock.Vector3.new(0, 5, 200))
local normalModel2, normalNape2 = makeTitan("Walker", mock.Vector3.new(0, 5, 10))
suite.Ctx.Targets.scan(true)
local titanList = suite.Ctx.Targets.getTitans()
local smartPick = suite.Ctx.CombatPro.selectTarget(titanList, { TargetPriority = "Smart" })
local debugList = {}
for _, entry in ipairs(titanList) do
	table.insert(
		debugList,
		string.format(
			"%s boss=%s immune=%s boats=%s usable=%s score=%.0f",
			tostring(entry.name),
			tostring(entry.isBoss),
			tostring(entry.isImmune),
			tostring(entry.isProtectingBoats),
			tostring(suite.Ctx.CombatPro.isUsable(entry)),
			suite.Ctx.CombatPro.score(entry, { TargetPriority = "Smart" })
		)
	)
end
check("smart targeting picks the boss over a closer normal titan", smartPick ~= nil and smartPick.model == bossModel, (smartPick and smartPick.name or "nil") .. " | " .. table.concat(debugList, " ; "))
normalModel2:Destroy()
bossModel:Destroy()

-- Macro recorder listens to the remote logger with the right signature.
local macro = suite.Ctx.MacroRecorder
local started = macro.startRecording("e2e test")
suite.Ctx.Remotes.post("Attacks", "Slash", true)
pcall(function()
	mock.services.UserInputService.InputBegan:Fire({ KeyCode = { Name = "E" } })
end)
local stopped = macro.stopRecording()
check("macro recording starts and stops", started == true and stopped == true)
local recordedRemote = nil
local recordedKey = nil
for _, action in ipairs(macro.actions) do
	if action.kind == "remote" then
		recordedRemote = action
	elseif action.kind == "key" then
		recordedKey = action
	end
end
check(
	"the macro records the remote action without the ok flag",
	recordedRemote ~= nil and recordedRemote.args[1] == "Attacks" and recordedRemote.args[2] == "Slash" and recordedRemote.args[3] == true and #recordedRemote.args == 3,
	recordedRemote and tostring(#recordedRemote.args) or "nil"
)
check("the macro records a pressed key while recording", recordedKey ~= nil and recordedKey.key == "E", recordedKey and tostring(recordedKey.key) or "nil")
macro.delete("e2e test")

-- The task sequencer accepts a queue and runs a wait step safely.
local sequencer = suite.Ctx.TaskSequencer
sequencer.setQueue({ "Wait:0.01", "Claim" })
check("the task sequencer stores its queue", #sequencer.getQueue() == 2 and suite.Config.Get().TaskQueue[1] == "Wait:0.01")
sequencer.stop()
sequencer.setQueue({})

-- Raid enrage guard contract: while the raid solver kites an enraged boss,
-- Farm holds position, Combat sends no attacks and CombatPro stands down.
local function waitReal(seconds)
	local deadline = os.clock() + seconds
	while os.clock() < deadline do
	end
end
settings.AutoFarm = true
suite.Ctx.state.raidEnraged = true
suite.Ctx.state.target = nil
postCalls = {}
mock.waits = 0
waitReal(0.5)
pcall(function()
	heartbeat:Fire(0.016)
end)
local attacksWhileEnraged = 0
for _, call in ipairs(postCalls) do
	if call[1] == "Attacks" or call[1] == "Hitboxes" then
		attacksWhileEnraged = attacksWhileEnraged + 1
	end
end
check("no attacks are sent while the raid enrage guard is active", attacksWhileEnraged == 0, tostring(attacksWhileEnraged))
check("the combat engine stands down while the raid enrage guard is active", suite.Ctx.CombatPro.state.active == false)
suite.Ctx.state.raidEnraged = false
postCalls = {}
mock.waits = 0
waitReal(0.5)
pcall(function()
	heartbeat:Fire(0.016)
end)
local attacksAfterEnrage = 0
for _, call in ipairs(postCalls) do
	if call[1] == "Attacks" then
		attacksAfterEnrage = attacksAfterEnrage + 1
	end
end
check("attacks resume after the raid enrage guard clears", attacksAfterEnrage > 0, tostring(attacksAfterEnrage))
check("the enrage guard cycle records no errors", suite.Diagnostics.report():find("errors:", 1, true) == nil, suite.Diagnostics.report())

-- Ping reads go through the client safe stats getter, not the plugin only one.
mock.services.Stats = {
	Network = {
		ServerStatsItem = {
			["Data Ping"] = {
				GetValue = function()
					error("plugin security")
				end,
				GetValueString = function()
					return "142.5"
				end,
			},
		},
	},
}
local pingValue = suite.Ctx.AfkLoop.currentPing(true)
check("the afk loop reads ping through the client safe stats getter", pingValue == 142.5, tostring(pingValue))
mock.services.Stats = nil

-- Admin panel: owner lock, server tools, console, master switch and spy.
local admin = suite.Ctx.Admin
local remoteSpy = suite.Ctx.RemoteSpy
check("the admin and spy modules are wired into the running suite", type(admin) == "table" and type(admin.runCommand) == "function" and type(remoteSpy) == "table")
check(
	"the default hard pin lists the main and test accounts",
	admin.PINNED_OWNER_IDS == "11106557187, 9268499163" and settings.AdminPinnedOwnerId == "",
	tostring(admin.PINNED_OWNER_IDS) .. " / " .. tostring(settings.AdminPinnedOwnerId)
)
mock.services.Players.LocalPlayer.UserId = 11106557187
local mainPinStatus = admin.status()
local mainPinClaim = admin.claim()
local mainPinRelease = admin.release(true)
check(
	"the main account is a pinned owner by default",
	mainPinStatus.pinned == true and mainPinStatus.isOwner == true and mainPinStatus.ownerUserId == 11106557187
		and mainPinClaim == true and mainPinRelease == false,
	tostring(mainPinStatus.reason)
)
mock.services.Players.LocalPlayer.UserId = 9268499163
local testPinStatus = admin.status()
local testPinClaim = admin.claim()
local testPinRelease = admin.release(true)
check(
	"the test account is also a pinned owner by default",
	testPinStatus.pinned == true and testPinStatus.isOwner == true and testPinStatus.ownerUserId == 9268499163
		and testPinClaim == true and testPinRelease == false,
	tostring(testPinStatus.reason)
)
mock.services.Players.LocalPlayer.UserId = 333333
local strangerPinStatus = admin.status()
local strangerPinClaim = admin.claim()
check(
	"a third account is locked out by the default pins",
	strangerPinStatus.pinned == true and strangerPinStatus.isOwner == false and strangerPinClaim == false,
	tostring(strangerPinStatus.reason)
)
settings.AdminPinnedOwnerId = ""
admin.PINNED_OWNER_IDS = ""
delfile("AOTRSuite/owner.json")
mock.services.Players.LocalPlayer.UserId = 424242
local adminStatus = admin.status()
check(
	"the admin lock starts unclaimed",
	adminStatus.available == true and adminStatus.claimed == false and adminStatus.isOwner == false,
	tostring(adminStatus.reason)
)
check(
	"the admin tools stay closed before an owner is claimed",
	admin.runCommand("info") == false and admin.teleportTo(1, 2, 3) == false and admin.setAutomation(true) == false and admin.serverInfo() == nil
)
local savedWritefile = writefile
writefile = nil
local noFileStatus = admin.status()
local noFileClaim = admin.claim()
writefile = savedWritefile
check(
	"the owner lock needs file access when no owner is pinned",
	noFileStatus.available == false and noFileStatus.isOwner == false and noFileClaim == false
)
local claimedOk, claimedMessage = admin.claim()
local claimedStatus = admin.status()
check(
	"the first account claims the owner lock",
	claimedOk == true and claimedStatus.claimed == true and claimedStatus.isOwner == true and claimedStatus.ownerUserId == 424242,
	tostring(claimedMessage)
)
check(
	"the owner file is stored on disk",
	filesApi.isfile("AOTRSuite/owner.json") == true and filesApi.readfile("AOTRSuite/owner.json"):find("424242", 1, true) ~= nil
)
mock.services.Players.LocalPlayer.UserId = 999999
local otherStatus = admin.status()
local otherClaim, otherMessage = admin.claim()
check(
	"another account cannot use or claim the admin panel",
	otherStatus.isOwner == false and otherClaim == false and admin.runCommand("owner") == false and admin.playersSummary(5):find("Owner lock", 1, true) ~= nil,
	tostring(otherMessage)
)
mock.services.Players.LocalPlayer.UserId = 424242
local helpOk, helpText = admin.runCommand("help")
check(
	"the admin console prints its command list",
	helpOk == true and type(helpText) == "string" and helpText:find("tp <x> <y> <z>", 1, true) ~= nil and helpText:find("everything on|off", 1, true) ~= nil
)
local infoOk, infoText = admin.runCommand("info")
check(
	"the admin console shows the server info",
	infoOk == true and infoText:find("Job ID: mock", 1, true) ~= nil and infoText:find("Place ID:", 1, true) ~= nil and infoText:find("Owner:", 1, true) ~= nil,
	tostring(infoText)
)
local playersOk, playersText = admin.runCommand("players")
check(
	"the admin console lists the players",
	playersOk == true and playersText:find("Tester", 1, true) ~= nil and playersText:find("424242", 1, true) ~= nil,
	tostring(playersText)
)
local infoTable = admin.serverInfo()
check(
	"the server info has the expected fields",
	type(infoTable) == "table" and infoTable.jobId == "mock" and infoTable.placeId == 14916516914 and infoTable.playerCount >= 1 and infoTable.isOwner == true
)
local setOk, setOutput = admin.runCommand("set MultiHit 7")
check("the admin console can set any config key", setOk == true and settings.MultiHit == 7, tostring(setOutput))
local badSet = admin.runCommand("set MultiHit banana")
local unknownSet = admin.runCommand("set NoSuchSetting 1")
local readOnlySet = admin.runCommand("set ConfigSchema 99")
check("the admin console rejects bad setting values and unknown keys", badSet == false and settings.MultiHit == 7 and unknownSet == false and readOnlySet == false and settings.ConfigSchema == suite.Ctx.Config.SCHEMA_VERSION)
local tableSetOk, tableSetText = admin.runCommand("set RollStopFamilies Alpha, Beta")
check(
	"the admin console accepts list values",
	tableSetOk == true and type(settings.RollStopFamilies) == "table" and settings.RollStopFamilies[1] == "Alpha" and settings.RollStopFamilies[2] == "Beta",
	tostring(tableSetText)
)
settings.RollStopFamilies = {}
local espOn = admin.runCommand("esp on")
local espAfterOn = settings.TitanEsp
local espOff = admin.runCommand("esp off")
check("the admin console toggles the ESP", espOn == true and espAfterOn == true and espOff == true and settings.TitanEsp == false)
local farmOnOk = admin.runCommand("farm on")
local farmAfterOn = settings.AutoFarm
local farmOffOk = admin.runCommand("farm off")
check("the admin console toggles the farm", farmOnOk == true and farmAfterOn == true and farmOffOk == true and settings.AutoFarm == false)
local tpOk, tpText = admin.runCommand("tp 12 34 56")
local tpPos = charRoot.CFrame.Position
check(
	"the admin console teleports the character",
	tpOk == true and math.abs(tpPos.X - 12) < 0.01 and math.abs(tpPos.Y - 34) < 0.01 and math.abs(tpPos.Z - 56) < 0.01,
	tostring(tpText)
)
check("the admin console validates teleport coordinates", admin.runCommand("tp 1 2") == false and admin.runCommand("tp 12 34 56abc") == false)
local coordsOk, coordsText = admin.runCommand("coords")
check(
	"the admin console reports the position",
	coordsOk == true and type(coordsText) == "string" and coordsText:find("(12.0, 34.0, 56.0)", 1, true) ~= nil,
	tostring(coordsText)
)
local ownerInfoOk, ownerInfoText = admin.runCommand("owner")
check("the admin console reports the owner status", ownerInfoOk == true and ownerInfoText:find("is owner: true", 1, true) ~= nil)
local saveOk, saveText = admin.runCommand("save")
local exportCommandOk, exportCommandText = admin.runCommand("export")
local configShowOk, configShowText = admin.runCommand("config")
check(
	"the admin console saves, exports and reads the profile",
	saveOk == true and exportCommandOk == true and type(exportCommandText) == "string" and exportCommandText:find("report saved:", 1, true) ~= nil
		and configShowOk == true and configShowText:find("active profile:", 1, true) ~= nil,
	tostring(saveText) .. " | " .. tostring(exportCommandText)
)
local selfTp, selfTpText = admin.teleportToPlayer("Tester")
check("the admin can teleport to a player", selfTp == true and tostring(selfTpText):find("Tester", 1, true) ~= nil, tostring(selfTpText))
local missingTp, missingTpText = admin.teleportToPlayer("NobodyHere")
check("teleporting to an unknown player fails cleanly", missingTp == false and tostring(missingTpText):find("not found", 1, true) ~= nil)
local beaconOk = admin.runCommand("beacon 10 20 30")
check("the admin console sets the world beacon", beaconOk == true and suite.Ctx.Visuals.getBeacon() ~= nil)
local beaconOff = admin.runCommand("beacon off")
check("the admin console clears the world beacon", beaconOff == true and suite.Ctx.Visuals.getBeacon() == nil)
local camera = mock.Workspace.CurrentCamera
local previousSubject = camera and camera.CameraSubject
local spectateOk, spectateText = admin.spectate("Tester")
check(
	"the admin can spectate a player",
	spectateOk == true and camera ~= nil and camera.CameraSubject ~= nil and admin.spectating() ~= nil,
	tostring(spectateText)
)
local unspectateOk = admin.runCommand("unspectate")
check(
	"the admin can stop spectating and the camera is restored",
	unspectateOk == true and camera.CameraSubject == previousSubject and admin.spectating() == nil
)
-- Spectating follows the target across a respawn and stops when it leaves.
admin.spectate("Tester")
local newCharacter = mock.Instance.new("Model", "Character")
newCharacter.Name = "Character"
local newRootPart = mock.Instance.new("BasePart", "HumanoidRootPart")
newRootPart.Name = "HumanoidRootPart"
newRootPart.Position = mock.Vector3.new(5, 5, 5)
newRootPart.Parent = newCharacter
local newHumanoid = mock.Instance.new("Humanoid", "Humanoid")
newHumanoid.Name = "Humanoid"
newHumanoid.Health = 100
newHumanoid.MaxHealth = 100
newHumanoid.Parent = newCharacter
localPlayer.Character = newCharacter
admin.update()
check("spectating follows the target across a respawn", camera.CameraSubject == newHumanoid, tostring(camera.CameraSubject))
localPlayer.Character = character
admin.update()
check("spectating rebinds when the character returns", camera.CameraSubject == charHumanoid)
local originalGetPlayers = mock.services.Players.GetPlayers
mock.services.Players.GetPlayers = function()
	return {}
end
admin.update()
mock.services.Players.GetPlayers = originalGetPlayers
check(
	"spectating stops when the target leaves the server",
	admin.spectating() == nil and camera.CameraSubject == previousSubject
)
local allOnOk, allOnText = admin.runCommand("everything on")
check(
	"the master switch enables the automation features",
	allOnOk == true and settings.AutoFarm == true and settings.AutoReload == true and settings.AutoStart == true
		and settings.AfkLoop == true and settings.CombatCombo == true and settings.RaidSolver == true
		and settings.RaidEnrageGuard == true and settings.AutoRoll == true and settings.AutoSalvage == true
		and settings.AutoCraft == true and settings.AutoUpgradeGear == true and settings.AutoEquipBest == true
		and settings.AutoServerHop == true and settings.AutoRejoin == true and settings.BuyBoosts == true
		and settings.AutoPotato == true and settings.WavesGetCrates == true and settings.AutoWaveDie == false,
	tostring(allOnText)
)
local allOffOk, allOffText = admin.runCommand("everything off")
check(
	"the master switch disables the automation features",
	allOffOk == true and settings.AutoFarm == false and settings.AutoReload == false and settings.AutoStart == false
		and settings.AfkLoop == false and settings.CombatCombo == false and settings.RaidSolver == false and settings.RaidEnrageGuard == false
		and settings.AutoRoll == false and settings.AutoSalvage == false and settings.AutoServerHop == false
		and settings.BuyBoosts == false and settings.AutoPotato == false and settings.AutoWaveDie == false,
	tostring(allOffText)
)
local spyToggle = admin.runCommand("spy on")
check("the spy command turns the remote spy on", spyToggle == true and settings.AdminRemoteSpy == true and remoteSpy.isEnabled() == true)
local spyStatusOk, spyStatusText = admin.runCommand("spy")
check("the spy command reports a status", spyStatusOk == true and type(spyStatusText) == "string" and spyStatusText:find("Spy:", 1, true) ~= nil)
check("the spy command rejects unknown arguments", admin.runCommand("spy nonsense") == false)
remoteSpy.clear()
postCalls = {}
suite.Ctx.Remotes.post("Attacks", "Slash", true)
suite.Ctx.Remotes.post("Attacks", "Slash", true)
suite.Ctx.Remotes.post("Character", "Jump")
local spyEntries = remoteSpy.list(3)
check(
	"the remote spy records outgoing calls newest first",
	remoteSpy.count() == 3 and spyEntries[1] and spyEntries[1].summary == "Character.Jump" and spyEntries[3] and spyEntries[3].summary == "Attacks.Slash(true)",
	tostring(remoteSpy.count()) .. "/" .. tostring(spyEntries[1] and spyEntries[1].summary)
)
local spyTop = remoteSpy.topActions(2)
check(
	"the remote spy ranks the top actions",
	type(spyTop) == "table" and spyTop[1] ~= nil and spyTop[1].action == "Attacks.Slash" and spyTop[1].count == 2
)
local spyExportPath, spyExportMessage = remoteSpy.export()
check(
	"the remote spy exports its log to a file",
	type(spyExportPath) == "string" and filesApi.isfile(spyExportPath) == true and filesApi.readfile(spyExportPath):find("Attacks.Slash", 1, true) ~= nil,
	tostring(spyExportPath) .. " " .. tostring(spyExportMessage)
)
local spyConsoleOk, spyConsoleText = admin.runCommand("spy export")
check(
	"the spy command exports through the console",
	spyConsoleOk == true and type(spyConsoleText) == "string" and spyConsoleText:find("remote spy log saved:", 1, true) ~= nil,
	tostring(spyConsoleText)
)
admin.runCommand("set AdminSpyBuffer 20")
remoteSpy.clear()
for index = 1, 25 do
	suite.Ctx.Remotes.post("Attacks", "Slash", index)
end
check("the remote spy buffer honours AdminSpyBuffer", remoteSpy.count() == 20, tostring(remoteSpy.count()))
admin.runCommand("set AdminSpyBuffer 200")
local spyOff = admin.runCommand("spy off")
local spyCountBefore = remoteSpy.count()
suite.Ctx.Remotes.post("Attacks", "Slash", true)
check("turning the spy off stops recording", spyOff == true and settings.AdminRemoteSpy == false and remoteSpy.count() == spyCountBefore)
local adminHistory = admin.history()
check(
	"the admin console keeps a command history",
	#adminHistory >= 15 and admin.lastOutput() == "remote spy off" and adminHistory[#adminHistory].ok == true
)
local spectateBeforeRelease = admin.spectate("Tester")
check("the owner can spectate again before release", spectateBeforeRelease == true and camera.CameraSubject == charHumanoid)
local riskyHop = admin.runCommand("hop")
local riskyRelease = admin.runCommand("release")
check("risky console commands need the confirm word", riskyHop == false and riskyRelease == false and admin.isOwner() == true)
local releasedOk, releasedMessage = admin.release(false)
check("releasing the owner lock needs confirmation", releasedOk == false and admin.isOwner() == true, tostring(releasedMessage))
local releaseOk, releaseText = admin.runCommand("release confirm")
check(
	"releasing the owner lock restores the camera, disables the spy and removes the file",
	releaseOk == true and admin.isOwner() == false and filesApi.isfile("AOTRSuite/owner.json") == false
		and camera.CameraSubject == previousSubject and settings.AdminRemoteSpy == false,
	tostring(releaseText)
)
local deniedSpyList = remoteSpy.list(5)
local deniedSpySummary = remoteSpy.summary(2)
local deniedSpySet = remoteSpy.setEnabled(true)
local deniedSpyClear = remoteSpy.clear()
local deniedSpyExport = remoteSpy.export()
check(
	"the spy and admin readers deny a released account",
	type(deniedSpyList) == "table" and #deniedSpyList == 0 and deniedSpySummary == "Owner only." and deniedSpySet == false
		and deniedSpyClear == false and deniedSpyExport == false and settings.AdminRemoteSpy == false
		and #admin.history() == 0 and admin.lastOutput() == "" and admin.stopSpectate() == false and admin.spectating() == nil,
	tostring(deniedSpySummary)
)
local releasedPlayerList = admin.listPlayers()
check(
	"the released account cannot read server or player data",
	admin.serverInfo() == nil and type(releasedPlayerList) == "table" and #releasedPlayerList == 0
		and admin.playersSummary(5):find("Owner lock", 1, true) ~= nil and remoteSpy.isEnabled() == false and remoteSpy.count() == 0
)
local reclaimOk = admin.claim()
check(
	"the owner lock can be claimed again after release with a clean session",
	reclaimOk == true and admin.isOwner() == true and remoteSpy.count() == 0 and #remoteSpy.list(5) == 0
		and #admin.history() == 0 and admin.lastOutput() == "",
	tostring(reclaimOk) .. " spy=" .. tostring(remoteSpy.count()) .. " hist=" .. tostring(#admin.history())
)
-- Pinned owner mode: an owner.pin file locks the panel to one account.
filesApi.writefile("AOTRSuite/owner.pin", "555001")
mock.services.Players.LocalPlayer.UserId = 555001
local pinStatus = admin.status()
local pinClaimOk, pinClaimText = admin.claim()
local pinReleaseOk, pinReleaseText = admin.release(true)
check(
	"a pinned owner id locks the admin panel to that account",
	pinStatus.pinned == true and pinStatus.claimed == true and pinStatus.isOwner == true and pinStatus.ownerUserId == 555001
		and pinClaimOk == true and pinReleaseOk == false,
	tostring(pinClaimText) .. " / " .. tostring(pinReleaseText)
)
mock.services.Players.LocalPlayer.UserId = 999999
local pinOtherStatus = admin.status()
local pinOtherClaim = admin.claim()
check(
	"another account cannot claim a pinned owner lock",
	pinOtherStatus.pinned == true and pinOtherStatus.isOwner == false and pinOtherClaim == false
		and admin.runCommand("owner") == false and admin.serverInfo() == nil
)
mock.services.Players.LocalPlayer.UserId = 424242
filesApi.delfile("AOTRSuite/owner.pin")
local afterPinStatus = admin.status()
check("removing the pin returns to the owner file lock", afterPinStatus.pinned == nil and afterPinStatus.isOwner == true)
-- Pinned owner mode from the AdminPinnedOwnerId setting (profile config).
settings.AdminPinnedOwnerId = "777002"
mock.services.Players.LocalPlayer.UserId = 777002
local settingPinStatus = admin.status()
local settingPinClaimOk, settingPinClaimText = admin.claim()
local settingPinReleaseOk = admin.release(true)
check(
	"an AdminPinnedOwnerId setting locks the admin panel before the first claim",
	settingPinStatus.pinned == true and settingPinStatus.claimed == true and settingPinStatus.isOwner == true
		and settingPinStatus.ownerUserId == 777002 and settingPinClaimOk == true and settingPinReleaseOk == false,
	tostring(settingPinClaimText)
)
mock.services.Players.LocalPlayer.UserId = 555003
local settingPinOtherStatus = admin.status()
local settingPinOtherClaim = admin.claim()
check(
	"another account cannot claim a setting pinned owner lock",
	settingPinOtherStatus.pinned == true and settingPinOtherStatus.isOwner == false and settingPinOtherClaim == false
		and admin.runCommand("owner") == false,
	tostring(settingPinOtherStatus.reason)
)
settings.AdminPinnedOwnerId = ""
mock.services.Players.LocalPlayer.UserId = 424242
local afterSettingPinStatus = admin.status()
check(
	"clearing AdminPinnedOwnerId returns to the owner file lock",
	afterSettingPinStatus.pinned == nil and afterSettingPinStatus.isOwner == true,
	tostring(afterSettingPinStatus.reason)
)
settings.AdminPinnedOwnerId = "12abc"
local invalidSettingStatus = admin.status()
check(
	"an invalid AdminPinnedOwnerId value is ignored",
	invalidSettingStatus.pinned == nil and invalidSettingStatus.isOwner == true,
	tostring(invalidSettingStatus.reason)
)
settings.AdminPinnedOwnerId = ""
settings.AdminPinnedOwnerId = "777002, 777003"
mock.services.Players.LocalPlayer.UserId = 777003
local multiPinStatus = admin.status()
local multiPinClaim = admin.claim()
local multiPinRelease = admin.release(true)
check(
	"an AdminPinnedOwnerId list accepts each pinned account",
	multiPinStatus.pinned == true and multiPinStatus.isOwner == true and multiPinStatus.ownerUserId == 777003
		and multiPinClaim == true and multiPinRelease == false,
	tostring(multiPinStatus.reason)
)
mock.services.Players.LocalPlayer.UserId = 777004
local outsidePinStatus = admin.status()
check(
	"an account outside the AdminPinnedOwnerId list is not owner",
	outsidePinStatus.pinned == true and outsidePinStatus.isOwner == false and admin.claim() == false,
	tostring(outsidePinStatus.reason)
)
settings.AdminPinnedOwnerId = ""
mock.services.Players.LocalPlayer.UserId = 424242
filesApi.writefile("AOTRSuite/owner.pin", '{"pinnedOwnerId":888004}')
mock.services.Players.LocalPlayer.UserId = 888004
local jsonPinStatus = admin.status()
local jsonPinClaim = admin.claim()
check(
	"an owner.pin file with a pinnedOwnerId JSON value pins the lock",
	jsonPinStatus.pinned == true and jsonPinStatus.isOwner == true and jsonPinStatus.ownerUserId == 888004
		and jsonPinClaim == true,
	tostring(jsonPinStatus.reason)
)
filesApi.writefile("AOTRSuite/owner.pin", "11106557187, 9268499163")
mock.services.Players.LocalPlayer.UserId = 9268499163
local listPinStatus = admin.status()
check(
	"an owner.pin file accepts a comma separated list",
	listPinStatus.pinned == true and listPinStatus.isOwner == true and listPinStatus.ownerUserId == 9268499163,
	tostring(listPinStatus.reason)
)
filesApi.writefile("AOTRSuite/owner.pin", '{"claimedAt":123456}')
mock.services.Players.LocalPlayer.UserId = 424242
local timestampPinStatus = admin.status()
check(
	"an owner.pin file without a pin key does not pin to a timestamp",
	timestampPinStatus.pinned == nil and timestampPinStatus.isOwner == true,
	tostring(timestampPinStatus.reason)
)
filesApi.delfile("AOTRSuite/owner.pin")
mock.services.Players.LocalPlayer.UserId = 424242
-- The built in interface builds the Admin tab for the owner as well.
local fallbackRebuildOk, fallbackRebuildError = pcall(suite.Ctx.Hub.build)
local adminTabButton = false
local ownerLockSeen = false
local fallbackRoot = mock.CoreGui:FindFirstChild("AOTRSuiteUI")
if fallbackRoot then
	for _, node in ipairs(fallbackRoot:GetDescendants()) do
		local text = nil
		pcall(function()
			text = node.Text
		end)
		if text == "Admin" then
			adminTabButton = true
		elseif text == "Owner lock" then
			ownerLockSeen = true
		end
	end
end
check(
	"the owner sees the Admin tab in the built in interface",
	fallbackRebuildOk == true and adminTabButton == true and ownerLockSeen == true,
	tostring(fallbackRebuildError)
)
check("the fallback admin build records no errors", suite.Diagnostics.report():find("errors:", 1, true) == nil, suite.Diagnostics.report())

-- Panic key: restore the character, stop the suite and remove the window.
settings.AutoFarm = true
charRoot.CanCollide = false
local panicked = suite.Ctx.Panic.trigger()
check("the panic key triggers", panicked == true)
check("the panic key stops the suite", genv.AOTRSuite.Running == false)
check("the panic key turns the farm off", settings.AutoFarm == false and settings.AutoStart == false)
check("the panic key removes the interface", mock.CoreGui:FindFirstChild("AOTRSuiteUI") == nil)
check("the panic key restores character collision", charRoot.CanCollide == true and charHumanoid.PlatformStand == false)
check("the panic key records a counter", (suite.Ctx.Stats.session.panics or 0) >= 1, tostring(suite.Ctx.Stats.session.panics))
check("the panic key disarms itself during stop", suite.Ctx.Panic.isListening() == false)
check("the stopped interface releases its window handle", suite.Ctx.Hub.window() == nil)
local hotkeyOk = pcall(function()
	mock.services.UserInputService.InputBegan:Fire({ KeyCode = { Name = "F2" } })
end)
check("the stopped interface ignores its hotkeys", hotkeyOk == true and settings.AutoFarm == false)

--------------------------------------------------------------------------------
-- Rayfield interface: strict schema stub
--------------------------------------------------------------------------------

section("Rayfield interface")

-- Mirrors the parts of the vendored Rayfield API that the hub calls, with
-- the same strict types: paragraphs read .Title, buttons take a string in
-- :Set and the window toggles through SetVisibility(boolean).
local function strictRayfieldStub()
	local provider = { buttons = {}, tabs = {} }
	local hidden = false
	local function element(kind, record)
		local object = { kind = kind, lastSet = nil }
		object.Set = function(_, value)
			object.lastSet = value
			if kind == "button" then
				if type(value) ~= "string" then
					error("Rayfield button Set expects a string, got " .. type(value), 0)
				end
			elseif kind == "paragraph" then
				if type(value) ~= "table" or type(value.Title) ~= "string" or type(value.Content) ~= "string" then
					error("Rayfield paragraph Set expects Title and Content strings", 0)
				end
			end
		end
		object.Refresh = function() end
		if record then
			table.insert(provider.buttons, object)
		end
		return object
	end
	local function tabObject()
		local tab = {}
		tab.CreateSection = function(_, name)
			return {}
		end
		tab.CreateToggle = function(_, settings)
			if type(settings) ~= "table" or type(settings.Name) ~= "string" then
				error("Rayfield toggle needs a Name string", 0)
			end
			return element("toggle")
		end
		tab.CreateSlider = function(_, settings)
			if type(settings) ~= "table" or type(settings.Name) ~= "string" then
				error("Rayfield slider needs a Name string", 0)
			end
			return element("slider")
		end
		tab.CreateDropdown = function(_, settings)
			if type(settings) ~= "table" or type(settings.Name) ~= "string" then
				error("Rayfield dropdown needs a Name string", 0)
			end
			return element("dropdown")
		end
		tab.CreateInput = function(_, settings)
			if type(settings) ~= "table" or type(settings.Name) ~= "string" then
				error("Rayfield input needs a Name string", 0)
			end
			return element("input")
		end
		tab.CreateButton = function(_, settings)
			if type(settings) ~= "table" or type(settings.Name) ~= "string" then
				error("Rayfield button needs a Name string", 0)
			end
			return element("button", true)
		end
		tab.CreateParagraph = function(_, settings)
			-- The vendored library writes ParagraphSettings.Title straight
			-- into a TextLabel, so a missing Title crashes the real game.
			if type(settings) ~= "table" or type(settings.Title) ~= "string" or type(settings.Content) ~= "string" then
				error("Rayfield paragraph needs Title and Content strings", 0)
			end
			return element("paragraph")
		end
		tab.CreateKeybind = function(_, settings)
			if type(settings) ~= "table" or type(settings.Name) ~= "string" then
				error("Rayfield keybind needs a Name string", 0)
			end
			return element("keybind")
		end
		return tab
	end
	provider.Notify = function()
		return nil
	end
	provider.CreateWindow = function(_, settings)
		if type(settings) ~= "table" or type(settings.Name) ~= "string" then
			error("Rayfield window needs a Name string", 0)
		end
		local window = {}
		window.CreateTab = function(_, name)
			if type(name) ~= "string" then
				error("Rayfield tab needs a Name string", 0)
			end
			table.insert(provider.tabs, name)
			return tabObject()
		end
		window.SetVisibility = function(_, visibility)
			if type(visibility) ~= "boolean" then
				error("Rayfield SetVisibility expects a boolean, got " .. type(visibility), 0)
			end
			hidden = not visibility
		end
		window.IsVisible = function()
			return not hidden
		end
		window.Destroy = function() end
		return window
	end
	return provider
end

-- The Rayfield boot runs as the default pinned owner account.
mock.services.Players.LocalPlayer.UserId = 11106557187
local rayfieldProvider = strictRayfieldStub()
local savedRayfield = bundle.Rayfield
bundle.Rayfield = rayfieldProvider
mock.spawned = {}
mock.waits = 0
local rayfieldBootOk, rayfieldBootError = pcall(bundle.main, bundle)
check("the bundle boots with the Rayfield interface", rayfieldBootOk == true, tostring(rayfieldBootError))
local rayfieldSuite = genv.AOTRSuite
check(
	"the Rayfield window is the one that opened",
	rayfieldSuite ~= nil and rayfieldSuite.Ctx.Hub.providerName() == "Rayfield",
	rayfieldSuite and tostring(rayfieldSuite.Ctx.Hub.providerName()) or "nil"
)
local rayfieldReport = rayfieldSuite and rayfieldSuite.Diagnostics.report() or ""
check("the Rayfield boot records no errors", rayfieldReport:find("errors:", 1, true) == nil, rayfieldReport)
local adminTabCount = 0
for _, tabName in ipairs(rayfieldProvider.tabs) do
	if tabName == "Admin" then
		adminTabCount = adminTabCount + 1
	end
end
check(
	"the claimed owner sees exactly one Admin tab",
	adminTabCount == 1 and rayfieldSuite.Ctx.Admin.isOwner() == true,
	tostring(adminTabCount) .. " tabs"
)
local keybindLabels = 0
for _, button in ipairs(rayfieldProvider.buttons) do
	if type(button.lastSet) == "string" and button.lastSet:find("Keybind:", 1, true) == 1 then
		keybindLabels = keybindLabels + 1
	end
end
check("the Rayfield keybind buttons get string labels", keybindLabels >= 4, tostring(keybindLabels))
local rayWindow = rayfieldSuite and rayfieldSuite.Ctx.Hub.window()
local toggleWorked = false
if rayWindow then
	rayWindow:SetVisibility(false)
	pcall(function()
		mock.services.UserInputService.InputBegan:Fire({ KeyCode = { Name = "RightShift" } })
	end)
	toggleWorked = rayWindow:IsVisible() == true
end
check("the ToggleUI hotkey hides and shows the Rayfield window", toggleWorked)

-- Cycle 2 integration: presets, new keys, export, core helpers and visuals.
local defaults = rayfieldSuite.Ctx.Config.DEFAULTS
check(
	"the bundle exposes the new config keys with safe defaults",
	defaults.CombatCombo == false and defaults.RaidEnrageGuard == false and defaults.ShifterBurstOnAwaken == false
		and defaults.RollSessionLimit == 0 and defaults.HopPingCheck == false and defaults.MacroSpeed == 1
		and defaults.UiOpacity == 100 and defaults.EspMaxDistance == 0 and type(defaults.ProximityWhitelist) == "table"
		and defaults.AutoPotato == false and defaults.WatchdogMaxRestarts == 0 and defaults.ConfigSchema == rayfieldSuite.Ctx.Config.SCHEMA_VERSION
)
local exportOk, exportPath = pcall(rayfieldSuite.Ctx.Diagnostics.export)
check("the diagnostics report exports to a file", exportOk == true and type(exportPath) == "string" and filesApi.isfile(exportPath) == true, tostring(exportPath))
local connectionBag = rayfieldSuite.Ctx.Core.connections()
local disconnected = 0
connectionBag.add({ Disconnect = function()
	disconnected = disconnected + 1
end })
connectionBag.add({ Disconnect = function()
	disconnected = disconnected + 1
end })
connectionBag.disconnectAll()
check("the core connection bag disconnects every connection", disconnected == 2 and connectionBag.count() == 0)
check("the core number helper clamps and falls back", rayfieldSuite.Ctx.Core.number("bad", 5) == 5 and rayfieldSuite.Ctx.Core.number(500, 5, 0, 100) == 100)
local beaconSet = rayfieldSuite.Ctx.Visuals.setBeacon({ x = 1, y = 2, z = 3 })
local beacon = rayfieldSuite.Ctx.Visuals.getBeacon()
pcall(rayfieldSuite.Ctx.Visuals.clearBeacon)
check("the visuals beacon accepts a position and clears it", beaconSet == true and beacon ~= nil and beacon.y == 2 and rayfieldSuite.Ctx.Visuals.getBeacon() == nil)
local presetNames = rayfieldSuite.Ctx.Hub.presetNames or {}
local presetProblems = {}
for _, presetName in ipairs(presetNames) do
	local preset = rayfieldSuite.Ctx.Hub.presetInfo(presetName)
	if type(preset) ~= "table" then
		table.insert(presetProblems, presetName .. ":missing")
	else
		for key in pairs(preset) do
			if defaults[key] == nil then
				table.insert(presetProblems, presetName .. "." .. key .. ":unknown")
			end
		end
		local appliedOk, applied = pcall(rayfieldSuite.Ctx.Hub.applyPreset, presetName)
		if not appliedOk or applied ~= true then
			table.insert(presetProblems, presetName .. ":apply")
		end
		local current = rayfieldSuite.Ctx.Config.Get()
		for key, value in pairs(preset) do
			if type(value) == "table" then
				if type(current[key]) ~= "table" then
					table.insert(presetProblems, presetName .. "." .. key .. ":type")
				end
			elseif current[key] ~= value then
				table.insert(presetProblems, presetName .. "." .. key .. ":value")
			end
		end
	end
end
check("every preset applies cleanly and uses only known keys", #presetNames == 5 and #presetProblems == 0, table.concat(presetProblems, ","))
check("switching presets records no errors", rayfieldSuite.Diagnostics.report():find("errors:", 1, true) == nil, rayfieldSuite.Diagnostics.report())

-- Presets are complete profiles over the keys they manage: switching from a
-- feature heavy preset to the stealth preset must turn the extra features off.
pcall(rayfieldSuite.Ctx.Hub.applyPreset, "Full-AFK")
pcall(rayfieldSuite.Ctx.Hub.applyPreset, "Raid-Carry")
pcall(rayfieldSuite.Ctx.Hub.applyPreset, "Legit/Stealth")
local afterSwitch = rayfieldSuite.Ctx.Config.Get()
check(
	"switching presets resets the keys the previous preset owned",
	afterSwitch.AutoFarm == true and afterSwitch.RaidSolver == false and afterSwitch.RaidEnrageGuard == false
		and afterSwitch.RaidPhaseAlerts == false and afterSwitch.AfkLoop == false and afterSwitch.AutoStart == false
		and afterSwitch.AutoPotato == false and afterSwitch.PotatoMode == 0 and afterSwitch.HudVisible == true
		and afterSwitch.TitanEsp == false,
	tostring(afterSwitch.RaidSolver) .. "," .. tostring(afterSwitch.AfkLoop) .. "," .. tostring(afterSwitch.PotatoMode)
)
check("switching presets records no errors", rayfieldSuite.Diagnostics.report():find("errors:", 1, true) == nil, rayfieldSuite.Diagnostics.report())

-- The Admin tab is bound to the pinned owner accounts: the pin cannot be
-- released, and rebuilding as another account hides the tab.
local ownerAdmin = rayfieldSuite.Ctx.Admin
local ownerReleaseOk = ownerAdmin.release(true)
mock.services.Players.LocalPlayer.UserId = 999999
rayfieldProvider.tabs = {}
local rebuildOk, rebuildError = pcall(rayfieldSuite.Ctx.Hub.build)
local tabsAfterBuild = {}
for _, tabName in ipairs(rayfieldProvider.tabs) do
	tabsAfterBuild[tabName] = (tabsAfterBuild[tabName] or 0) + 1
end
check(
	"the Admin tab is hidden for a non-owner account",
	ownerReleaseOk == false and rebuildOk == true and (tabsAfterBuild["Admin"] or 0) == 0
		and (tabsAfterBuild["Config"] or 0) >= 1 and (tabsAfterBuild["Diagnostics"] or 0) >= 1,
	tostring(rebuildError) .. " tabs=" .. table.concat(rayfieldProvider.tabs, ",")
)
check("the non-owner rebuild records no errors", rayfieldSuite.Diagnostics.report():find("errors:", 1, true) == nil, rayfieldSuite.Diagnostics.report())
mock.services.Players.LocalPlayer.UserId = 424242

local rayStopOk, rayStopError = pcall(function()
	rayfieldSuite.Stop()
end)
check("the Rayfield suite stops cleanly", rayStopOk == true and rayfieldSuite.Running == false, tostring(rayStopError))
check("stopping the Rayfield suite clears its window handle", rayfieldSuite.Ctx.Hub.window() == nil)
bundle.Rayfield = savedRayfield

--------------------------------------------------------------------------------
-- Standalone bundle: real boot after the first suites stopped
--------------------------------------------------------------------------------

section("Standalone bundle")
mock.spawned = {}
mock.waits = 0
local standaloneBootOk, standaloneBootError = pcall(standalone.main, standalone)
check("the standalone bundle boots without an error", standaloneBootOk == true, tostring(standaloneBootError))
local standaloneSuite = genv.AOTRSuite
check("the standalone suite is running", standaloneSuite ~= nil and standaloneSuite ~= rayfieldSuite and standaloneSuite.Running == true)
check(
	"the standalone build is pinned to the default owner accounts",
	standaloneSuite ~= nil and standaloneSuite.Ctx.Admin.isOwner() == false
		and standaloneSuite.Ctx.Admin.status().pinned == true
		and standaloneSuite.Ctx.Admin.PINNED_OWNER_IDS == "11106557187, 9268499163"
)
check("the standalone build opens its own interface", mock.CoreGui:FindFirstChild("AOTRSuiteUI") ~= nil)
local standaloneReport = standaloneSuite and standaloneSuite.Diagnostics and standaloneSuite.Diagnostics.report() or ""
check("the standalone build uses the built in interface", standaloneReport:find("interface: built in", 1, true) ~= nil, standaloneReport)
check("the standalone boot records no errors", standaloneReport:find("errors:", 1, true) == nil, standaloneReport)
local standaloneLoops = mock.runSpawned()
check("the standalone loops run without an error", #standaloneLoops == 0, table.concat(standaloneLoops, " | "))
local standaloneStopOk = pcall(function()
	standaloneSuite.Stop()
end)
check(
	"the standalone suite stops cleanly",
	standaloneStopOk == true and standaloneSuite.Running == false and mock.CoreGui:FindFirstChild("AOTRSuiteUI") == nil
)

--------------------------------------------------------------------------------
-- Result
--------------------------------------------------------------------------------

print("")
if failures > 0 then
	print(("%d of %d checks failed."):format(failures, checks))
	error("test run failed", 0)
end
print(("all %d checks passed."):format(checks))




