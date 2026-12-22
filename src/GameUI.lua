--[[
	AOTR Suite :: GameUI
	Everything that touches the game's own interface.

	Verified layout of Attack on Titan: Revolution (place 13379208636 / 14916516914):

		PlayerGui.Interface
		  .Title_Screen
		    .Slots.A.Select_A
		    .Buttons.Play
		  .Warning.Prompt.Main.No
		  .Missions
		    .Prompt.Selection.Missions
		    .Missions.Main.Maps.Maps.<Map>_Missions
		    .Missions.Main.Info.Main.Buttons.Creation_Missions
		    .Info.Main.Info.Modifiers.Modifiers_Buttons
		    .Info.Main.Info.Modifiers.Options.<Modifier>
		    .Info.Main.Info.Main.Info_Buttons.Begin
		  .Rewards
		    .Main.Info.Main.Buttons.Retry
		    .Main.Info.Main.Buttons.Leave_2
		  .HUD.Main.Top["7"].Blades.Inner.Bar.Gradient
		  .HUD.Main.Top["7"].Gas.Inner.Bar.Gradient

	Paths change between game updates, so every lookup has a keyword based
	fallback that searches the interface tree instead of trusting a path.
]]

return function(Ctx)
	local Util = Ctx.Util
	local GameUI = {}

	local Players = game:GetService("Players")

	local function playerGui()
		local player = Util.LocalPlayer or Players.LocalPlayer
		if not player then
			return nil
		end
		return player:FindFirstChildOfClass("PlayerGui")
	end

	------------------------------------------------------------------
	-- Core lookups
	------------------------------------------------------------------

	GameUI.interface = function()
		local gui = playerGui()
		if not gui then
			return nil
		end
		return gui:FindFirstChild("Interface") or gui
	end

	GameUI.find = function(path)
		local root = GameUI.interface()
		if not root then
			return nil
		end
		local node = root
		for segment in string.gmatch(path, "[^%.]+") do
			node = node:FindFirstChild(segment)
			if not node then
				return nil
			end
		end
		return node
	end

	GameUI.missions = function()
		return GameUI.find("Missions")
	end

	GameUI.rewards = function()
		return GameUI.find("Rewards")
	end

	GameUI.hud = function()
		return GameUI.find("HUD")
	end

	GameUI.titleScreen = function()
		return GameUI.find("Title_Screen")
	end

	------------------------------------------------------------------
	-- Keyword driven search
	------------------------------------------------------------------

	local CLICKABLE = { "TextButton", "ImageButton" }

	-- The game wraps most buttons as <Name>/Interact (a TextButton without
	-- text) next to <Name>/Title (the visible caption). The label therefore
	-- has to include the caption, the parent name and the grandparent name
	-- so a button can be found by what the player sees on it.
	local function labelOf(object)
		local parts = {}
		local ok, result = pcall(function()
			if object:IsA("TextLabel") or object:IsA("TextButton") then
				return object.Text or ""
			elseif object:IsA("ImageButton") or object:IsA("ImageLabel") then
				return object.ImageLabel and object.ImageLabel.Text or ""
			end
			return ""
		end)
		if ok and type(result) == "string" and result ~= "" then
			table.insert(parts, result)
		end
		table.insert(parts, tostring(object.Name or ""))
		pcall(function()
			for _, child in ipairs(object:GetChildren()) do
				if child:IsA("TextLabel") then
					table.insert(parts, tostring(child.Text or ""))
				end
			end
			local parent = object.Parent
			if parent then
				table.insert(parts, tostring(parent.Name or ""))
				for _, sibling in ipairs(parent:GetChildren()) do
					if sibling ~= object then
						local siblingIsButton = false
						pcall(function()
							siblingIsButton = sibling:IsA("TextButton") or sibling:IsA("ImageButton")
						end)
						if not siblingIsButton then
							if sibling:IsA("TextLabel") then
								table.insert(parts, tostring(sibling.Text or ""))
							else
								-- The caption of a wrapper entry: <Name>/Inner/Title.
								local caption = sibling:FindFirstChildWhichIsA("TextLabel")
								if caption then
									table.insert(parts, tostring(caption.Text or ""))
								end
							end
						end
					end
				end
				local grandParent = parent.Parent
				if grandParent then
					table.insert(parts, tostring(grandParent.Name or ""))
				end
			end
		end)
		return table.concat(parts, " "):lower()
	end

	-- Finds clickable elements whose text or name contains any keyword.
	GameUI.findClickables = function(root, keywords, requireVisible)
		local results = {}
		root = root or GameUI.interface()
		if not root then
			return results
		end
		if type(keywords) == "string" then
			keywords = { keywords }
		end
		local lowered = {}
		for index, keyword in ipairs(keywords) do
			lowered[index] = string.lower(tostring(keyword))
		end
		local candidates = Util.findAllDeep(root, function(node)
			for _, class in ipairs(CLICKABLE) do
				if node:IsA(class) then
					return true
				end
			end
			return false
		end, 12)
		for _, node in ipairs(candidates) do
			local label = labelOf(node)
			for _, keyword in ipairs(lowered) do
				if keyword ~= "" and string.find(label, keyword, 1, true) then
					if not requireVisible or Util.isVisible(node) then
						table.insert(results, node)
					end
					break
				end
			end
		end
		return results
	end

	-- First visible clickable whose text or name contains a keyword.
	GameUI.findVisible = function(keywords, root)
		local matches = GameUI.findClickables(root or GameUI.interface(), keywords, true)
		return matches[1]
	end

	-- Clicks the first visible match. Returns true when a click was sent.
	GameUI.clickKeyword = function(keywords, root)
		local node = GameUI.findVisible(keywords, root)
		if not node then
			return false
		end
		return Util.click(node)
	end

	-- True when a visible label or button contains the fragment.
	GameUI.hasVisibleText = function(fragment, root)
		fragment = string.lower(tostring(fragment or ""))
		if fragment == "" then
			return false
		end
		root = root or GameUI.interface()
		if not root then
			return false
		end
		local ok, found = pcall(function()
			return Util.findDeep(root, function(node)
				if not (node:IsA("TextLabel") or node:IsA("TextButton")) then
					return false
				end
				local text = string.lower(node.Text or "")
				if string.find(text, fragment, 1, true) == nil then
					return false
				end
				return Util.isVisible(node)
			end, 12)
		end)
		return ok and found ~= nil
	end

	-- Trimmed visible label texts, capped to `limit` entries.
	GameUI.visibleTexts = function(root, limit)
		local texts = {}
		limit = tonumber(limit) or 60
		root = root or GameUI.interface()
		if not root then
			return texts
		end
		local ok, labels = pcall(function()
			return Util.findAllDeep(root, function(node)
				return node:IsA("TextLabel") or node:IsA("TextButton")
			end, 12)
		end)
		if not ok or type(labels) ~= "table" then
			return texts
		end
		for _, label in ipairs(labels) do
			if #texts >= limit then
				break
			end
			if Util.isVisible(label) then
				local text = (label.Text or ""):match("^%s*(.-)%s*$")
				if text and text ~= "" then
					table.insert(texts, text)
				end
			end
		end
		return texts
	end

	GameUI.clickFirst = function(root, keywords, requireVisible)
		local matches = GameUI.findClickables(root, keywords, requireVisible)
		if #matches == 0 then
			return false
		end
		return Util.click(matches[1])
	end

	-- Opens a top level menu of the interface by its name. The singular
	-- form is tried as well so "Missions" also matches the "Mission" tile.
	GameUI.openMenu = function(name)
		if type(name) ~= "string" or name == "" then
			return false
		end
		local keywords = { name }
		if #name > 3 and string.sub(name, -1) == "s" then
			table.insert(keywords, string.sub(name, 1, -2))
		end
		local matches = GameUI.findClickables(GameUI.interface(), keywords, true)
		if #matches == 0 then
			return false
		end
		return Util.click(matches[1])
	end

	------------------------------------------------------------------
	-- HUD readouts
	------------------------------------------------------------------

	-- Reads the number displayed on a HUD gauge. The gauge stores the
	-- value as text on the Gradient label, e.g. "12/60".
	GameUI.readGauge = function(path)
		local node = GameUI.find(path)
		if not node then
			return nil
		end
		local text = ""
		if node:IsA("TextLabel") or node:IsA("TextButton") then
			text = node.Text or ""
		else
			local label = node:FindFirstChildWhichIsA("TextLabel", true)
			text = label and label.Text or ""
		end
		local current, maximum = text:match("(%d+)%s*/%s*(%d+)")
		if current then
			return tonumber(current), tonumber(maximum)
		end
		local single = text:match("(%d+)")
		return tonumber(single), nil
	end

	GameUI.blades = function()
		return GameUI.readGauge('HUD.Main.Top["7"].Blades.Inner.Bar.Gradient')
	end

	GameUI.gas = function()
		return GameUI.readGauge('HUD.Main.Top["7"].Gas.Inner.Bar.Gradient')
	end

	-- Mission timer, the game keeps it somewhere in the HUD as mm:ss.
	GameUI.missionTimer = function()
		local hud = GameUI.hud()
		if not hud then
			return nil
		end
		local label = Util.findDeep(hud, function(node)
			if not (node:IsA("TextLabel") or node:IsA("TextButton")) then
				return false
			end
			local text = node.Text or ""
			return text:match("^%d+:%d+$") ~= nil
		end, 10)
		if not label then
			return nil
		end
		local minutes, seconds = label.Text:match("(%d+):(%d+)")
		if not minutes then
			return nil
		end
		return tonumber(minutes) * 60 + tonumber(seconds)
	end

	------------------------------------------------------------------
	-- Rewards screen
	------------------------------------------------------------------

	GameUI.rewardsVisible = function()
		local rewards = GameUI.rewards()
		if not rewards then
			return false
		end
		return rewards.Visible == true
	end

	GameUI.retryButton = function()
		local button = GameUI.find("Rewards.Main.Info.Main.Buttons.Retry")
		if button and Util.isVisible(button) then
			return button
		end
		local matches = GameUI.findClickables(GameUI.rewards(), { "Retry" }, true)
		return matches[1]
	end

	GameUI.leaveButton = function()
		local button = GameUI.find("Rewards.Main.Info.Main.Buttons.Leave_2")
		if button and Util.isVisible(button) then
			return button
		end
		local matches = GameUI.findClickables(GameUI.rewards(), { "Leave" }, true)
		return matches[1]
	end

	------------------------------------------------------------------
	-- Slot selection (lobby)
	------------------------------------------------------------------

	-- Picks a save slot on the title screen. A locked or empty slot has no
	-- visible Select button, so every other slot is tried in turn.
	GameUI.selectSlot = function(slot)
		local screen = GameUI.titleScreen()
		if not screen then
			return false
		end
		local slots = screen:FindFirstChild("Slots")
		if not slots then
			return GameUI.clickFirst(screen, { "Select_" .. tostring(slot or "A"), "Select_" }, true)
		end
		local order = {}
		if slot ~= nil then
			table.insert(order, tostring(slot))
		end
		for _, child in ipairs(slots:GetChildren()) do
			if child.Name ~= slot then
				table.insert(order, child.Name)
			end
		end
		for _, key in ipairs(order) do
			local entry = slots:FindFirstChild(key)
			local button = entry and entry:FindFirstChild("Select_" .. tostring(key))
			if button and Util.isVisible(button) then
				return Util.click(button)
			end
		end
		return false
	end

	------------------------------------------------------------------
	-- Text scraping (used for drop lists)
	------------------------------------------------------------------

	-- Collects the visible text of a container, one entry per label.
	GameUI.collectText = function(root, filter)
		local output = {}
		root = root or GameUI.interface()
		if not root then
			return output
		end
		local labels = Util.findAllDeep(root, function(node)
			return node:IsA("TextLabel") or node:IsA("TextButton")
		end, 12)
		for _, label in ipairs(labels) do
			if Util.isVisible(label) then
				local text = (label.Text or ""):match("^%s*(.-)%s*$")
				if text and text ~= "" then
					if type(filter) == "function" then
						if filter(text, label) then
							table.insert(output, { text = text, node = label })
						end
					else
						table.insert(output, { text = text, node = label })
					end
				end
			end
		end
		return output
	end

	return GameUI
end
