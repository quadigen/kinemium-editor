-- Clickable viewport markers for individual Cloth anchor and pin Attachments.
-- The actual Attachment remains the selection target, never a fake Part.
local UI = require("@internal/editor_ui")
local Selection = game:GetService("Selection")
local UserInputService = game:GetService("UserInputService")
local Markers = {}

local LIMIT = 32
local REFRESH = 0.25
local buttons = {}
local targets = {}
local cloth
local nextRefresh = 0

local function currentCloth()
	for _, item in ipairs(Selection:Get() or {}) do
		if UI.isAlive(item) and item:IsA("Cloth") and item.Parent then
			return item
		end
	end
	return nil
end

local function targetsFor(object)
	local result, used = {}, {}
	local function add(target, label, index)
		if #result >= LIMIT or not target or not UI.isAlive(target) or used[target] then
			return
		end
		if not target:IsA("Attachment") or not target.Parent then
			return
		end
		used[target] = true
		table.insert(result, { target = target, label = label, index = index })
	end
	local ok0, anchor0 = pcall(function()
		return object.Attachment0
	end)
	if ok0 then add(anchor0, "A0", "Attachment0") end
	local ok1, anchor1 = pcall(function()
		return object.Attachment1
	end)
	if ok1 then add(anchor1, "A1", "Attachment1") end
	local ok, pins = pcall(function()
		return object:GetPins()
	end)
	if ok and type(pins) == "table" then
		local ids = {}
		for index, target in pairs(pins) do
			if type(index) == "number" and target then
				table.insert(ids, index)
			end
		end
		table.sort(ids)
		for _, index in ipairs(ids) do
			add(pins[index], "P" .. index, "PinAttachment" .. index)
		end
	end
	return result
end

local function marker(index, overlay)
	local found = buttons[index]
	if found then
		return found
	end
	local button, label = UI.button(
		overlay, "", UDim2.fromOffset(0, 0), UDim2.fromOffset(58, 23),
		function()
			local item = buttons[index] and buttons[index].target
			if not item or not UI.isAlive(item.target) or not item.target.Parent then return end
			local additive = UserInputService:IsKeyDown(Enum.KeyCode.LeftShift)
				or UserInputService:IsKeyDown(Enum.KeyCode.RightShift)
				or UserInputService:IsKeyDown(Enum.KeyCode.LeftControl)
				or UserInputService:IsKeyDown(Enum.KeyCode.RightControl)
			if additive then
				local selection = table.clone(Selection:Get() or {})
				for _, selected in ipairs(selection) do
					if selected == item.target then return end
				end
				table.insert(selection, item.target)
				Selection:Set(selection)
			else
				Selection:Set({ item.target })
			end
		end,
		{
			icon = "builtin://icons/Attachment.svg",
			iconSize = 13,
			paddingX = 3,
			textSize = UI.tokens.type.caption,
			textColor = UI.tokens.color.text,
			color = UI.tokens.color.panelRaised,
			hoverColor = UI.tokens.color.selection,
			borderColor = UI.tokens.color.accent,
			radius = UI.tokens.radius.sm,
		}
	)
	button.Name = "ClothAttachmentMarker" .. index
	button.ZIndex = 85
	label.ZIndex = 86
	button.Visible = false
	found = { button = button, label = label }
	buttons[index] = found
	return found
end

function Markers.update(viewport)
	local object = currentCloth()
	if object ~= cloth or os.clock() >= nextRefresh then
		cloth = object
		nextRefresh = os.clock() + REFRESH
		targets = object and targetsFor(object) or {}
	end
	if not object or not viewport.IsSceneVisible() or viewport.GetSelectionTool() then
		for _, entry in ipairs(buttons) do entry.button.Visible = false end
		return
	end
	local camera = workspace.CurrentCamera
	local overlay = viewport.GetOverlay()
	if not camera or not overlay then return end
	for index, item in ipairs(targets) do
		local entry = marker(index, overlay)
		entry.target = item
		entry.label.Text = item.label
		if entry.reference ~= item.index or entry.attachment ~= item.target then
			entry.reference, entry.attachment = item.index, item.target
			UI.tooltip(entry.button, item.index .. "  |  " .. item.target:GetFullName(), { placement = "above" })
		end
		local ok, position = pcall(function()
			return item.target.WorldPosition
		end)
		local visible = false
		if ok and typeof(position) == "Vector3" then
			local onscreen, x, y = camera:WorldToViewportPoint(position)
			if onscreen then
				local screen = viewport.ViewportToScreenPoint(Vector2.new(x, y))
				if screen then
					local relative = screen - overlay.AbsolutePosition
					if relative.X > 0 and relative.Y > 0
						and relative.X < overlay.AbsoluteSize.X and relative.Y < overlay.AbsoluteSize.Y then
						entry.button.Position = UDim2.fromOffset(relative.X - 29, relative.Y - 32)
						visible = true
					end
				end
			end
		end
		entry.button.Visible = visible
	end
	for index = #targets + 1, #buttons do
		buttons[index].button.Visible = false
	end
end

return Markers
