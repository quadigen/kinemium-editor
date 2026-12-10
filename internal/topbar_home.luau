local Selection = game:GetService("Selection")
if (IsServer or IsClient) or IsPlaytest then
	return nil
end
local viewport = require("@internal/viewport")
local UI = require("@internal/editor_ui")
local terrain_editor = require("@internal/terrain_editor")
local material_editor = require("@internal/material_editor")
local animator = require("@internal/animator")
local tokens = UI.tokens
local Preferences = require("@internal/preferences")

local function selectedBaseParts()
	local parts, seen = {}, {}
	local function add(object)
		if object:IsA("BasePart") and not seen[object] then
			seen[object] = true
			table.insert(parts, object)
		end
	end
	for _, object in ipairs(Selection:Get() or {}) do
		add(object)
		if object:IsA("Model") or object:IsA("Folder") then
			for _, descendant in ipairs(object:GetDescendants()) do
				add(descendant)
			end
		end
	end
	return parts
end

local function toggleAnchor()
	local parts = selectedBaseParts()
	if #parts == 0 then
		UI.toast("Anchor", { type = "info", title = "Nothing to anchor", message = "Select a part or a model first." })
		return
	end
	local anchor = false
	for _, part in ipairs(parts) do
		if not part.Anchored then
			anchor = true
			break
		end
	end
	local before = {}
	for index, part in ipairs(parts) do
		before[index] = part.Anchored
		part.Anchored = anchor
	end
	UI.history.record((anchor and "Anchor " or "Unanchor ") .. #parts .. " part(s)", function()
		for index, part in ipairs(parts) do
			part.Anchored = before[index]
		end
	end, function()
		for _, part in ipairs(parts) do
			part.Anchored = anchor
		end
	end)
end

local function alreadyWelded(a, b)
	for _, holder in ipairs({ a, b }) do
		for _, child in ipairs(holder:GetChildren()) do
			if child:IsA("WeldConstraint") then
				local p0, p1 = child.Part0, child.Part1
				if (p0 == a and p1 == b) or (p0 == b and p1 == a) then
					return true
				end
			end
		end
	end
	return false
end

local function weldSelection()
	local parts = selectedBaseParts()
	if #parts < 2 then
		UI.toast("Weld", {
			type = "info",
			title = "Select more parts",
			message = "Select two or more parts, or a model, to weld them together.",
		})
		return
	end
	local root = parts[1]
	local selected = Selection:Get()
	if #selected == 1 and selected[1]:IsA("Model") then
		local ok, primary = pcall(function()
			return selected[1].PrimaryPart
		end)
		if ok and primary and table.find(parts, primary) then
			root = primary
		end
	end
	local changes = {}
	for _, part in ipairs(parts) do
		if part ~= root and not alreadyWelded(root, part) then
			local weld = Instance.new("WeldConstraint")
			weld.Name = "Weld"
			weld.Part0 = root
			weld.Part1 = part
			weld.Parent = part
			table.insert(changes, { object = weld, before = nil, after = part })
		end
	end
	if #changes == 0 then
		UI.toast("Weld", { type = "info", title = "Already welded", message = "These parts are already welded together." })
		return
	end
	UI.history.recordParents("Weld " .. #changes + 1 .. " parts", changes)
	UI.toast("Weld", {
		type = "success",
		title = "Welded",
		message = ("Welded %d part(s) to %s."):format(#changes, root.Name),
	})
end

return {
	name = "Home",
	buttons = {
		{
			name = "history_actions",
			type = "custom",
			width = 96,
			create = function(parent, colors, position, size)
				UI.buttonList(parent, position, size, {
					{ name = "Undo", callback = UI.history.undo },
					{ name = "Redo", callback = UI.history.redo },
				}, { scale = 0.9 })
			end,
		},
		{
			type = "separator",
		},
		{
			name = "Paste",
			icon = "clipboard.svg",
			callback = function()
				require("@internal/explorer").Paste()
			end,
		},
		{
			name = "clipboard_actions",
			type = "custom",
			width = 80,
			create = function(parent, colors, position, size)
				UI.buttonList(parent, position, size, {
					{ name = "Cut", icon = "cut.svg", callback = function() require("@internal/explorer").Cut() end },
					{ name = "Copy", icon = "copy.svg", callback = function() require("@internal/explorer").Copy() end },
					{ name = "Paste Into", icon = "paste_clipboard.svg", callback = function() require("@internal/explorer").PasteInto() end },
				}, { scale = 0.8 })
			end,
		},
		{
			type = "separator",
		},
		{
			name = "3d_actions",
			type = "custom",
			width = 223,
			create = function(parent, colors, position, size)
				local selectedTool = "select"
				local buttons = {
					{
						name = "Select",
						icon = "Cursor.svg",
						callback = function()
							viewport.ActivateTool("select")
							selectedTool = "select"
						end,
					},
					{
						name = "Move",
						icon = "Move.svg",
						callback = function()
							viewport.ActivateTool("position")
							selectedTool = "position"
						end,
					},
					{
						name = "Rotate",
						icon = "Rotate.svg",
						callback = function()
							viewport.ActivateTool("rotate")
							selectedTool = "rotate"
						end,
					},
					{
						name = "Scale",
						icon = "Size.svg",
						callback = function()
							viewport.ActivateTool("size")
							selectedTool = "size"
						end,
					},
				}

				local container = UI.frame(parent, position, size, colors.surface, tokens.radius.sm)
				local layout = Instance.new("UIListLayout")
				layout.FillDirection = Enum.FillDirection.Horizontal
				layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
				layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
				layout.Padding = UDim.new(0, 5)
				layout.Parent = container

				local controllers = {}

				for index, button in ipairs(buttons) do
					local new, _, controller = UI.TopbarButton(container, button, {
						position = UDim2.fromOffset(0, 0),
						size = UDim2.new(0, 52, 1, 0),
						colors = colors,
						radius = tokens.radius.sm,
					})

					new.LayoutOrder = index
					table.insert(controllers, controller)

					new.Activated:Connect(function()
						if button.callback then
							button.callback()
						end

						for _, other in ipairs(controllers) do
							other:SetSelected(other == controller, true)
						end
					end)
				end
			end,
		},
		{
			type = "separator",
		},
		{
			name = "size_configure",
			type = "custom",
			width = 130,
			create = function(parent, colors, position, size)
				local newPos = UDim2.new(position.X.Scale, position.X.Offset, position.Y.Scale, position.Y.Offset + 2)
				local panel = UI.frame(parent, newPos, size, colors.surface, tokens.radius.sm)

				local layout = Instance.new("UIListLayout")
				layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
				layout.FillDirection = Enum.FillDirection.Vertical
				layout.Padding = UDim.new(0, 5)
				layout.Parent = panel

				-- studs
				local studContainer =
					UI.frame(panel, UDim2.fromOffset(0, 0), UDim2.new(1, -20, 0, 22), colors.surface, tokens.radius.sm)

				local studLayout = Instance.new("UIListLayout")
				studLayout.FillDirection = Enum.FillDirection.Horizontal
				studLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
				studLayout.Padding = UDim.new(0, 2)
				studLayout.Parent = studContainer

				local stud_frame, stud_checkbox = UI.checkbox(
					studContainer,
					nil,
					UDim2.fromOffset(8, 8),
					Preferences.get("moveGridSnap"),
					function(value)
						Preferences.set("moveGridSnap", value)
					end
				)
				stud_frame.Size = UDim2.new(0, 22, 0, 22)
				stud_frame.LayoutOrder = -10

				local studInput =
					UI.input(studContainer, Preferences.get("moveGridSize") .. " Studs", UDim2.fromOffset(0, 0), UDim2.new(1, -24, 1, 0), {})

				-- rotation
				local rotationContainer =
					UI.frame(panel, UDim2.fromOffset(0, 0), UDim2.new(1, -20, 0, 22), colors.surface, tokens.radius.sm)

				local rotationLayout = Instance.new("UIListLayout")
				rotationLayout.FillDirection = Enum.FillDirection.Horizontal
				rotationLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
				rotationLayout.Padding = UDim.new(0, 2)
				rotationLayout.Parent = rotationContainer

				local rotation_frame, rotation_checkbox = UI.checkbox(
					rotationContainer,
					nil,
					UDim2.fromOffset(8, 8),
					Preferences.get("rotationGridSnap"),
					function(value)
						Preferences.set("rotationGridSnap", value)
					end
				)
				rotation_frame.Size = UDim2.new(0, 22, 0, 22)
				rotation_frame.LayoutOrder = -10

				local rotation = UI.input(rotationContainer, Preferences.get("rotationGridSize") .. " degrees", UDim2.fromOffset(0, 0), UDim2.new(1, -24, 1, 0), {})

				studInput.FocusLost:Connect(function()
					local value = tonumber(studInput.Text)
					if value and value > 0 then
						viewport.SetSnap("handles", value)
					end
					studInput.Text = ""
					studInput.PlaceholderText = Preferences.get("moveGridSize") .. " Studs"
				end)

				rotation.FocusLost:Connect(function()
					local value = tonumber(rotation.Text)
					if value and value > 0 then
						viewport.SetSnap("archandles", value)
					end
					rotation.Text = ""
					rotation.PlaceholderText = Preferences.get("rotationGridSize") .. " degrees"
				end)

				return panel
			end,
		},

		{
			type = "separator",
		},
		{
			name = [[Terrain Editor]],
			width = 80,
			icon = "Terrain.svg",
			callback = function()
				terrain_editor.Toggle()
			end,
		},
		{
			name = [[Material Maker]],
			width = 80,
			icon = "Terrain.svg",
			callback = function()
				material_editor.Toggle()
			end,
		},
		{
			name = [[Animator]],
			width = 80,
			icon = "Terrain.svg",
			callback = function()
				if IsWeb then
					UI.toast("Animator", {
						type = "info",
						title = "Animator is desktop-only",
						message = "The animation editor is not available in the browser build yet.",
					})
				else
					animator.Toggle()
				end
			end,
		},
		{
			type = "separator",
		},
		{
			name = "model_actions",
			type = "custom",
			width = 80,
			create = function(parent, colors, position, size)
				UI.buttonList(parent, position, size, {
					{ name = "Toggle Anchor", icon = "anchor.svg", callback = toggleAnchor },
					{ name = "Weld", icon = "link.svg", callback = weldSelection },
				}, { scale = 0.8 })
			end,
		},
	},
}
