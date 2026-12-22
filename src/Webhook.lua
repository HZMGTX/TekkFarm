--[[
	AOTR Suite :: Webhook
	Discord reporting.

	The mission report is a "TekkFarm | Rewards Logger" embed styled like a
	rewards log:
		User:          the Roblox username in a code block
		Player Stats:  Level, Gold, Gems, Canes, Pumpkins and XP as code
		Mission Stats: Time Taken and Difficulty, next to Player Stats
		Drops:         formatted currency drops and reward screen items
		Session Stats: Missions, Raids, Waves, Titans and Reloads
		Safety Status: Shadow Ban and Safety Check lines

	"Time Taken" reports the real mission duration that the Safety module
	measured, not the wall clock time of the script.
	Numbers use comma separators (320,095,512) like the in-game values.

	Rich alerts
	-----------
	Webhook.alert(kind, title, lines, options) sends a short color coded
	embed for single events (rare drops, raid clears, level ups, staff
	nearby, panic, disconnect, roll stop). Alerts only go out when the
	webhook is enabled and the WebhookAlerts toggle is on. They are rate
	limited per kind and globally, and are sent through a bounded alert
	queue served by a worker task so the gameplay loops never wait on HTTP.

	Cycle 3 additions: configurable queue capacity (WebhookQueueSize),
	retries with a delay (WebhookRetries, WebhookRetryDelay), periodic
	session summary embeds (WebhookSummary, WebhookSummaryInterval) and
	colors for the ChestRare, RaidPhase, SessionSummary and Watchdog kinds.
	Dropped alerts no longer consume the rate limit window and HTTP error
	status codes count as failed sends.

	Cycle 4 additions: the alert rate limits are configurable through
	WebhookGlobalCooldown and WebhookKindCooldown (defaults 2 and 5 s).
]]

return function(Ctx)
	local Util = Ctx.Util
	local Core = Ctx.Core
	local Webhook = {}

	local previousSnapshot = nil

	------------------------------------------------------------------
	-- Helpers
	------------------------------------------------------------------

	local function config()
		local ok, result = pcall(function()
			return Ctx.Config.Get()
		end)
		if ok and type(result) == "table" then
			return result
		end
		return {}
	end

	local function coreNow()
		if Core and type(Core.now) == "function" then
			return Core.now()
		end
		return os.clock()
	end

	local function currencyList()
		local ok, list = pcall(function()
			return Ctx.Stats.CURRENCIES
		end)
		if ok and type(list) == "table" then
			return list
		end
		return {}
	end

	-- 320095512 -> "320,095,512". Discord code blocks look best with the
	-- full in-game value instead of 320.10M.
	local function commas(number)
		local value = tonumber(number)
		if value == nil then
			return "0"
		end
		local negative = value < 0
		value = math.abs(value)
		local text = string.reverse(tostring(math.floor(value + 0.5)))
		text = string.gsub(text, "(%d%d%d)", "%1,")
		text = string.reverse(text)
		if string.sub(text, 1, 1) == "," then
			text = string.sub(text, 2)
		end
		if negative then
			text = "-" .. text
		end
		return text
	end

	-- Wraps lines in a Discord code block. Backticks inside the text are
	-- replaced so a drop name can never close the block early.
	local function codeBlock(lines)
		if type(lines) ~= "table" then
			lines = { tostring(lines or "") }
		end
		local cleaned = {}
		for _, line in ipairs(lines) do
			local safeLine = string.gsub(tostring(line), "```", "'''")
			table.insert(cleaned, safeLine)
		end
		local body = table.concat(cleaned, "\n")
		if #body > 990 then
			body = string.sub(body, 1, 987) .. "..."
		end
		return "```\n" .. body .. "\n```"
	end

	Webhook.enabled = function()
		local settings = config()
		return settings.Webhook == true
		and type(settings.WebhookLink) == "string"
		and settings.WebhookLink:match("^https?://") ~= nil
	end

	------------------------------------------------------------------
	-- Drops
	------------------------------------------------------------------

	-- The drop list is built from two sources:
	--   1. the currency delta between the start and the end of a mission
	--   2. the text of the rewards screen
	local function currencyDrops()
		local drops = {}
		if type(previousSnapshot) ~= "table" then
			return drops
		end
		local okSnapshot, current = pcall(function()
			return Ctx.Stats.snapshot()
		end)
		if not okSnapshot or type(current) ~= "table" then
			return drops
		end
		local okCurrencies, currencies = pcall(function()
			return Ctx.Stats.CURRENCIES
		end)
		if not okCurrencies or type(currencies) ~= "table" then
			return drops
		end
		for _, entry in ipairs(currencies) do
			local before = previousSnapshot[entry.key]
			local after = current[entry.key]
			if type(before) == "number" and type(after) == "number" then
				local delta = after - before
				if delta > 0 then
					table.insert(drops, {
						name = entry.label,
						amount = delta,
						text = string.format("%s: %s", entry.label, commas(delta)),
					})
				end
			end
		end
		return drops
	end

	local REWARD_SCRAP_PATTERN = "^[%+%-]?[%d%.]+%s+%a"

	-- Scrapes the rewards screen for item names that are not currencies.
	local function screenDrops()
		local drops = {}
		local okRewards, rewards = pcall(function()
			return Ctx.GameUI.rewards()
		end)
		if not okRewards or not rewards or not rewards.Visible then
			return drops
		end
		local okEntries, entries = pcall(function()
			return Ctx.GameUI.collectText(rewards, function(text)
				return text:match(REWARD_SCRAP_PATTERN) ~= nil
					and not text:match("^[%d%.]+%s+[Ss]econds?$")
			end)
		end)
		if not okEntries or type(entries) ~= "table" then
			return drops
		end
		local seen = {}
		for _, entry in ipairs(entries) do
			local key = string.lower(entry.text)
			if not seen[key] then
				seen[key] = true
				table.insert(drops, {
					name = entry.text,
					amount = nil,
					text = entry.text,
				})
			end
		end
		return drops
	end

	Webhook.collectDrops = function()
		local drops = currencyDrops()
		for _, drop in ipairs(screenDrops()) do
			table.insert(drops, drop)
		end
		return drops
	end

	Webhook.markBaseline = function()
		local ok, snapshot = pcall(function()
			return Ctx.Stats.snapshot()
		end)
		previousSnapshot = ok and type(snapshot) == "table" and snapshot or nil
	end

	------------------------------------------------------------------
	-- Embed
	------------------------------------------------------------------

	local STAT_ORDER = { Level = 1, Gold = 2, Gems = 3, Canes = 4, Pumpkins = 5, XP = 6 }

	local function sortedCurrencies()
		local list = {}
		for index, entry in ipairs(currencyList()) do
			list[index] = entry
		end
		table.sort(list, function(a, b)
			local orderA = STAT_ORDER[a.key] or 90
			local orderB = STAT_ORDER[b.key] or 90
			if orderA == orderB then
				return tostring(a.label) < tostring(b.label)
			end
			return orderA < orderB
		end)
		return list
	end

	local function statLines(snapshot)
		local lines = {}
		for _, entry in ipairs(sortedCurrencies()) do
			local value = snapshot[entry.key]
			if type(value) == "number" then
				table.insert(lines, string.format("%s: %s", entry.label, commas(value)))
			end
		end
		return lines
	end

	-- 61 -> "00:01:01". The rewards logger shows hours even when zero.
	local function missionDurationText(duration)
		local seconds = math.max(0, math.floor(tonumber(duration) or 0))
		return string.format("%02d:%02d:%02d", math.floor(seconds / 3600), math.floor((seconds % 3600) / 60), seconds % 60)
	end

	local function missionDifficulty()
		local raw = config().AutoStartDifficulty
		if type(raw) == "string" and raw ~= "" then
			return raw
		end
		return "Unknown"
	end

	-- Mirrors the Safety Status block of the rewards logger: the shadow ban
	-- state first, then the safety check result.
	local function safetyLines()
		local clean = true
		local flags = {}
		pcall(function()
			local shadowBan = Ctx.ShadowBan
			if not shadowBan then
				return
			end
			if type(shadowBan.isClean) == "function" then
				clean = shadowBan.isClean() == true
			end
			local state = shadowBan.state
			if type(state) == "table" then
				if state.clean ~= nil then
					clean = state.clean == true
				end
				if type(state.flags) == "table" and #state.flags > 0 then
					flags = state.flags
				end
			end
			if type(shadowBan.flags) == "function" then
				local readFlags = shadowBan.flags()
				if type(readFlags) == "table" and #readFlags > 0 then
					flags = readFlags
				end
			end
		end)
		local safe = clean and #flags == 0
		local lines = {
			"Shadow Ban: " .. (safe and "Safe" or "Flagged"),
			"Safety Check: " .. (safe and "Clean" or "Review"),
		}
		if not safe and #flags > 0 then
			table.insert(lines, "Flags: " .. table.concat(flags, ", "))
		end
		return lines
	end

	local function dropLines(drops)
		local lines = {}
		for _, drop in ipairs(drops or {}) do
			local text = drop.text
			if drop.amount ~= nil and drop.name ~= nil then
				text = string.format("%s: %s", tostring(drop.name), commas(drop.amount))
			elseif type(text) == "string" then
				local amount, name = string.match(text, "^%s*%+?([%d,%.]+)%s+(.+)$")
				if amount and name and name ~= "" then
					local number = tonumber((string.gsub(amount, ",", "")))
					if number then
						text = string.format("%s: %s", name, commas(number))
					end
				end
			end
			if text ~= nil then
				table.insert(lines, tostring(text))
			end
		end
		if #lines == 0 then
			lines = { "None" }
		end
		return lines
	end

	local function statsFields(snapshot, duration)
		local settings = config()
		local fields = {}

		if settings.ShowUsername ~= false then
			table.insert(fields, {
				name = "User:",
				value = codeBlock(tostring(snapshot.username or snapshot.displayName or "?")),
				inline = false,
			})
		end

		local playerLines = statLines(snapshot)
		if #playerLines == 0 then
			playerLines = { "No data" }
		end
		table.insert(fields, {
			name = "Player Stats:",
			value = codeBlock(playerLines),
			inline = true,
		})

		table.insert(fields, {
			name = "Mission Stats:",
			value = codeBlock({
				"Time Taken: " .. missionDurationText(duration),
				"Difficulty: " .. missionDifficulty(),
			}),
			inline = true,
		})

		return fields
	end

	local function sessionLines(snapshot)
		local session = type(snapshot.session) == "table" and snapshot.session or {}
		return {
			string.format("Missions: %d", tonumber(session.missions) or 0),
			string.format("Raids: %d", tonumber(session.raids) or 0),
			string.format("Waves: %d", tonumber(session.waves) or 0),
			string.format("Titans: %d", tonumber(session.titansKilled) or 0),
			string.format("Reloads: %d", tonumber(session.bladesReloaded) or 0),
		}
	end

	Webhook.buildPayload = function(title, duration, drops)
		local okSnapshot, snapshot = pcall(function()
			return Ctx.Stats.snapshot()
		end)
		if not okSnapshot or type(snapshot) ~= "table" then
			snapshot = { session = {} }
		end
		local fields = statsFields(snapshot, duration)
		table.insert(fields, {
			name = "Drops:",
			value = codeBlock(dropLines(drops)),
			inline = false,
		})
		table.insert(fields, {
			name = "Session Stats:",
			value = codeBlock(sessionLines(snapshot)),
			inline = false,
		})
		table.insert(fields, {
			name = "Safety Status:",
			value = codeBlock(safetyLines()),
			inline = false,
		})
		return {
			embeds = {
				{
					title = "TekkFarm | " .. tostring(title or "Rewards Logger"),
					color = 11141375,
					timestamp = os.date("!%Y-%m-%dT%H:%M:%SZ"),
					fields = fields,
					footer = { text = "TekkFarm" },
				},
			},
		}
	end

	------------------------------------------------------------------
	-- Sending
	------------------------------------------------------------------

	Webhook.send = function(title, duration, drops)
		local settings = config()
		if not Webhook.enabled() then
			return false
		end
		local ok, result, errText = pcall(function()
			local payload = Webhook.buildPayload(title, duration, drops)
			local body = Util.jsonEncode(payload)
			if not body then
				return false, "json encode failed"
			end
			local response = Util.httpRequest({
				Url = settings.WebhookLink,
				Method = "POST",
				Headers = { ["Content-Type"] = "application/json" },
				Body = body,
			})
			if not response then
				return false, "request failed"
			end
			local status = tonumber(response.StatusCode or response.status or response.statusCode) or 200
			if status >= 400 then
				return false, "HTTP " .. tostring(status)
			end
			return true, nil
		end)
		if not ok then
			Webhook.alerts.failed = (Webhook.alerts.failed or 0) + 1
			Webhook.alerts.lastError = tostring(result)
			Util.warn("webhook send failed:", tostring(result))
			return false
		end
		if result ~= true then
			Webhook.alerts.failed = (Webhook.alerts.failed or 0) + 1
			Webhook.alerts.lastError = tostring(errText or "request failed")
			Util.warn("webhook send failed:", tostring(errText))
			return false
		end
		return true
	end

	-- Sends the end of mission report with the real mission duration.
	Webhook.reportMission = function(drops)
		local duration = 0
		pcall(function()
			duration = tonumber(Ctx.Safety.lastDuration()) or 0
			if duration <= 0 then
				duration = tonumber(Ctx.Safety.elapsed()) or 0
			end
		end)
		return Webhook.send("Rewards Logger", duration, drops)
	end

	Webhook.test = function()
		return Webhook.send("Webhook Test", 0, {})
	end

	------------------------------------------------------------------
	-- Rich alerts
	------------------------------------------------------------------

	local ALERT_COLORS = {
		RareDrop = 16766720,
		RaidClear = 5763719,
		LevelUp = 3447003,
		Disconnect = 15548997,
		Panic = 15548997,
		Staff = 15105570,
		RollStop = 10181046,
		ChestRare = 16766720,
		RaidPhase = 10181046,
		SessionSummary = 3447003,
		Watchdog = 15105570,
	}
	local DEFAULT_ALERT_COLOR = 11141375

	-- Default alert queue capacity. WebhookQueueSize may raise or lower it
	-- (clamped 1..64). WebhookRetries adds retry attempts on failed sends.
	local DEFAULT_QUEUE_SIZE = 8
	local MAX_QUEUE_SIZE = 64
	local MAX_RETRIES = 5

	Webhook.alerts = {
		sent = 0,
		failed = 0,
		pending = 0,
		dropped = 0,
		retried = 0,
		lastAt = 0,
		lastKind = nil,
		lastError = nil,
	}

	local alertHistory
	if Core and type(Core.ring) == "function" then
		alertHistory = Core.ring(20)
	end

	local lastAlertByKind = {}
	local lastAlertGlobal = -math.huge
	local queue = {}
	local workerActive = false
	local summaryState = { lastAt = nil, count = 0, lastSentAt = nil }

	local function truncate(text, limit)
		text = tostring(text or "")
		if #text > limit then
			return text:sub(1, limit - 3) .. "..."
		end
		return text
	end

	Webhook.alertColor = function(kind)
		return ALERT_COLORS[kind] or DEFAULT_ALERT_COLOR
	end

	-- Turns a WebhookMention setting into Discord mention text. A bare
	-- numeric user id becomes "<@id>"; anything else (for example "<@&42>",
	-- "<@123>" or "@here") is sent as written, limited to 100 characters.
	-- The mention is only added to RareDrop and RaidClear alerts and only
	-- when WebhookMentionOnRare is on. Returns nil when no mention applies.
	Webhook.mentionFor = function(kind, settings)
		settings = settings or config()
		if settings.WebhookMentionOnRare ~= true then
			return nil
		end
		local kindKey = tostring(kind or "")
		if kindKey ~= "RareDrop" and kindKey ~= "RaidClear" then
			return nil
		end
		local raw = settings.WebhookMention
		if type(raw) ~= "string" then
			return nil
		end
		raw = raw:match("^%s*(.-)%s*$") or ""
		if raw == "" then
			return nil
		end
		if raw:match("^%d+$") then
			raw = "<@" .. raw .. ">"
		end
		if #raw > 100 then
			raw = raw:sub(1, 100)
		end
		return raw
	end

	Webhook.buildAlertPayload = function(kind, title, lines, options)
		options = options or {}
		local settings = config()

		local bodyLines = {}
		if type(lines) == "string" then
			lines = { lines }
		end
		if type(lines) == "table" then
			for _, line in ipairs(lines) do
				if line ~= nil then
					table.insert(bodyLines, tostring(line))
				end
			end
		end
		local description = table.concat(bodyLines, "\n")
		if #description > 1800 then
			description = description:sub(1, 1797) .. "..."
		end

		local fields = {}
		if type(options.fields) == "table" then
			for _, field in ipairs(options.fields) do
				if type(field) == "table" and field.name ~= nil and #fields < 20 then
					table.insert(fields, {
						name = truncate(field.name, 256),
						value = truncate(field.value or "-", 1024),
						inline = field.inline == true,
					})
				end
			end
		end

		if options.includeStats == true and #fields < 20 then
			local ok, snapshot = pcall(function()
				return Ctx.Stats.snapshot()
			end)
			if ok and type(snapshot) == "table" then
				local parts = statLines(snapshot)
				if #parts > 0 then
					table.insert(fields, {
						name = "Player Stats:",
						value = codeBlock(parts),
						inline = false,
					})
				end
			end
		end

		local playerName = "Unknown"
		if Util.LocalPlayer and Util.LocalPlayer.Name then
			playerName = tostring(Util.LocalPlayer.Name)
		end
		if settings.ShowUsername ~= false and options.skipPlayer ~= true and #fields < 25 then
			table.insert(fields, 1, {
				name = "User:",
				value = codeBlock(playerName),
				inline = true,
			})
		end

		local embed = {
			title = truncate("TekkFarm | " .. tostring(title or "Alert"), 256),
			color = ALERT_COLORS[kind] or DEFAULT_ALERT_COLOR,
			timestamp = os.date("!%Y-%m-%dT%H:%M:%SZ"),
			footer = { text = "TekkFarm" },
		}
		if description ~= "" then
			embed.description = description
		end
		if #fields > 0 then
			embed.fields = fields
		end

		local payload = { embeds = { embed } }
		local mention = Webhook.mentionFor(kind, settings)
		if mention ~= nil then
			payload.content = mention
		end
		return payload
	end

	------------------------------------------------------------------
	-- Bounded alert queue with retries
	------------------------------------------------------------------
	-- Alerts are queued in order and sent by one worker task so the gameplay
	-- loops never wait on HTTP. The queue size (WebhookQueueSize, default 8)
	-- and retries (WebhookRetries, WebhookRetryDelay) come from the config.

	local function queueCapacity()
		return math.floor(Util.clamp(tonumber(config().WebhookQueueSize) or DEFAULT_QUEUE_SIZE, 1, MAX_QUEUE_SIZE))
	end

	local function retryPolicy()
		local settings = config()
		local retries = math.floor(Util.clamp(tonumber(settings.WebhookRetries) or 0, 0, MAX_RETRIES))
		local delay = Util.clamp(tonumber(settings.WebhookRetryDelay) or 1, 0, 30)
		return retries, delay
	end

	local function pushHistory(kindKey, title, success, attempts)
		if alertHistory and type(alertHistory.push) == "function" then
			alertHistory.push({
				kind = kindKey,
				title = tostring(title or ""),
				at = coreNow(),
				ok = success == true,
				attempts = attempts,
			})
		end
	end

	local function finishAlert(item, success, errText)
		Webhook.alerts.pending = math.max(0, (Webhook.alerts.pending or 0) - 1)
		if success then
			Webhook.alerts.sent = (Webhook.alerts.sent or 0) + 1
			Webhook.alerts.lastAt = coreNow()
			Webhook.alerts.lastKind = item.kind
			Webhook.alerts.lastError = nil
		else
			Webhook.alerts.failed = (Webhook.alerts.failed or 0) + 1
			Webhook.alerts.lastError = errText
		end
		pushHistory(item.kind, item.title, success, (tonumber(item.attempts) or 0) + 1)
	end

	-- Sends one prepared alert. Returns true or false plus an error text.
	local function postAlert(url, payload)
		local okCall, sent, errText = pcall(function()
			local body = Util.jsonEncode(payload)
			if not body then
				return false, "json encode failed"
			end
			local response = Util.httpRequest({
				Url = url,
				Method = "POST",
				Headers = { ["Content-Type"] = "application/json" },
				Body = body,
			})
			if response == nil then
				return false, "request failed"
			end
			local status = tonumber(response.StatusCode or response.status or response.statusCode) or 200
			if status >= 400 then
				return false, "HTTP " .. tostring(status)
			end
			return true, nil
		end)
		if not okCall then
			return false, tostring(sent)
		end
		return sent == true, errText
	end

	local function runAlertQueue()
		if workerActive then
			return
		end
		workerActive = true
		local ok, err = pcall(function()
			while #queue > 0 do
				local item = table.remove(queue, 1)
				local sent, errText = postAlert(item.url, item.payload)
				if not sent and (tonumber(item.attempts) or 0) < (tonumber(item.maxRetries) or 0) then
					item.attempts = (tonumber(item.attempts) or 0) + 1
					Webhook.alerts.retried = (Webhook.alerts.retried or 0) + 1
					table.insert(queue, 1, item)
					if (tonumber(item.retryDelay) or 0) > 0 then
						task.wait(item.retryDelay)
					end
				else
					finishAlert(item, sent, errText)
				end
			end
		end)
		workerActive = false
		if not ok then
			-- Never leave items pending when the worker stops early.
			while #queue > 0 do
				local item = table.remove(queue, 1)
				finishAlert(item, false, tostring(err))
			end
		end
	end

	local function scheduleAlertWorker()
		task.spawn(runAlertQueue)
	end

	Webhook.queueState = function()
		return {
			pending = Webhook.alerts.pending or 0,
			queued = #queue,
			capacity = queueCapacity(),
			workerActive = workerActive == true,
			retried = Webhook.alerts.retried or 0,
			sent = Webhook.alerts.sent or 0,
			failed = Webhook.alerts.failed or 0,
			dropped = Webhook.alerts.dropped or 0,
		}
	end

	-- Drops every queued alert without sending it. The pending count follows.
	Webhook.clearQueue = function()
		local removed = #queue
		while #queue > 0 do
			local item = table.remove(queue, 1)
			Webhook.alerts.pending = math.max(0, (Webhook.alerts.pending or 0) - 1)
			Webhook.alerts.dropped = (Webhook.alerts.dropped or 0) + 1
			pushHistory(item.kind, item.title, false, (tonumber(item.attempts) or 0) + 1)
		end
		return removed
	end

	-- Sends one event embed. Returns true when the alert was queued, false
	-- when alerts are disabled, rate limited or the queue is full.
	Webhook.alert = function(kind, title, lines, options)
		options = options or {}
		if not Webhook.enabled() then
			return false
		end
		local settings = config()
		if settings.WebhookAlerts ~= true and options.force ~= true then
			return false
		end

		local now = coreNow()
		local globalCooldown = Util.clamp(tonumber(settings.WebhookGlobalCooldown) or 2, 0, 60)
		if now - lastAlertGlobal < globalCooldown then
			return false
		end
		local kindKey = tostring(kind or "Default")
		local kindCooldown = Util.clamp(tonumber(settings.WebhookKindCooldown) or 5, 0, 120)
		local lastKind = lastAlertByKind[kindKey] or -math.huge
		if now - lastKind < kindCooldown then
			return false
		end

		local capacity = queueCapacity()
		if (Webhook.alerts.pending or 0) >= capacity then
			Webhook.alerts.dropped = (Webhook.alerts.dropped or 0) + 1
			Webhook.alerts.lastError = "alert queue full"
			return false
		end

		local url = settings.WebhookLink
		if type(url) ~= "string" then
			return false
		end

		local payload = nil
		local okBuild, built = pcall(Webhook.buildAlertPayload, kindKey, title, lines, options)
		if okBuild and type(built) == "table" then
			payload = built
		end
		if not payload then
			Webhook.alerts.failed = (Webhook.alerts.failed or 0) + 1
			Webhook.alerts.lastError = "payload build failed"
			return false
		end

		-- Only an accepted alert uses the rate limit window.
		lastAlertByKind[kindKey] = now
		lastAlertGlobal = now

		local retries, retryDelay = retryPolicy()
		table.insert(queue, {
			kind = kindKey,
			title = tostring(title or ""),
			payload = payload,
			url = url,
			attempts = 0,
			maxRetries = retries,
			retryDelay = retryDelay,
			queuedAt = now,
		})
		Webhook.alerts.pending = (Webhook.alerts.pending or 0) + 1
		scheduleAlertWorker()
		return true
	end

	------------------------------------------------------------------
	-- Periodic session summary
	------------------------------------------------------------------

	local function sessionSummaryLines()
		local lines = {}
		local ok, snapshot = pcall(function()
			return Ctx.Stats.snapshot()
		end)
		if ok and type(snapshot) == "table" then
			local session = type(snapshot.session) == "table" and snapshot.session or {}
			table.insert(lines, string.format("Missions: %d", tonumber(session.missions) or 0))
			table.insert(lines, string.format("Raids: %d", tonumber(session.raids) or 0))
			table.insert(lines, string.format("Waves: %d", tonumber(session.waves) or 0))
			table.insert(lines, string.format("Titans: %d", tonumber(session.titansKilled) or 0))
			local currencies = {}
			for _, entry in ipairs(currencyList()) do
				local value = snapshot[entry.key]
				if type(value) == "number" then
					table.insert(currencies, string.format("%s: %s", entry.label, Util.formatNumber(value)))
				end
			end
			if #currencies > 0 then
				table.insert(lines, table.concat(currencies, ", "))
			end
		end
		table.insert(lines, string.format(
			"Alerts: %d sent, %d failed, %d dropped",
			tonumber(Webhook.alerts.sent) or 0,
			tonumber(Webhook.alerts.failed) or 0,
			tonumber(Webhook.alerts.dropped) or 0
		))
		return lines
	end

	Webhook.summaryText = function()
		return table.concat(sessionSummaryLines(), "\n")
	end

	Webhook.summaryInfo = function()
		local settings = config()
		return {
			lastAt = summaryState.lastAt,
			lastSentAt = summaryState.lastSentAt,
			count = summaryState.count,
			interval = math.floor(Util.clamp(tonumber(settings.WebhookSummaryInterval) or 300, 30, 3600)),
		}
	end

	-- Sends the session summary now. Returns true when the alert is queued.
	Webhook.emitSummary = function(force)
		local settings = config()
		if settings.WebhookSummary ~= true and force ~= true then
			return false
		end
		local ok = Webhook.alert("SessionSummary", "Session summary", sessionSummaryLines(), {
			fields = {
				{
					name = "Alerts",
					value = string.format("%d sent / %d failed / %d dropped", tonumber(Webhook.alerts.sent) or 0, tonumber(Webhook.alerts.failed) or 0, tonumber(Webhook.alerts.dropped) or 0),
					inline = true,
				},
			},
		})
		if ok then
			summaryState.lastSentAt = coreNow()
			summaryState.count = (summaryState.count or 0) + 1
		end
		return ok
	end

	-- Called from the Stealth heartbeat. Sends the periodic session summary
	-- when WebhookSummary is on and the interval elapsed.
	Webhook.tick = function(time)
		local settings = config()
		local interval = math.floor(Util.clamp(tonumber(settings.WebhookSummaryInterval) or 300, 30, 3600))
		local now = tonumber(time) or coreNow()
		if settings.WebhookSummary ~= true or settings.WebhookAlerts ~= true then
			summaryState.lastAt = now
			return false
		end
		if summaryState.lastAt == nil then
			summaryState.lastAt = now
			return false
		end
		if now - summaryState.lastAt < interval then
			return false
		end
		if not Webhook.enabled() then
			return false
		end
		local okSummary = Webhook.emitSummary(false)
		if okSummary then
			summaryState.lastAt = now
		end
		return okSummary
	end

	Webhook.alertHistory = function(limit)
		local list = {}
		if alertHistory and type(alertHistory.list) == "function" then
			list = alertHistory.list()
		end
		limit = tonumber(limit) or #list
		if limit < 0 then
			limit = 0
		end
		if limit < #list then
			local tail = {}
			for index = #list - limit + 1, #list do
				table.insert(tail, list[index])
			end
			return tail
		end
		return list
	end

	Webhook.resetAlertLimits = function()
		lastAlertByKind = {}
		lastAlertGlobal = -math.huge
	end

	return Webhook
end
