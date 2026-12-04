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

local function selectedPart()
	local selected = Selection:Get()
	local object = selected and selected[1]
	if object and (object:IsA("Part") or object:IsA("MeshPart") or object:IsA("Model")) then
		return object
	end
	return nil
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
				viewport.ActivateTool("size")
			end,
		},
		{
			name = "clipboard_actions",
			type = "custom",
			width = 80,
			create = function(parent, colors, position, size)
				UI.buttonList(parent, position, size, {
					{ name = "Cut", icon = "cut.svg", callback = function() end },
					{ name = "Copy", icon = "copy.svg", callback = function() end },
					{ name = "Paste Into", icon = "paste_clipboard.svg", callback = function() end },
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
			name = [[Material Editor]],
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
					{
						name = "Toggle Anchor",
						icon = "cut.svg",
						callback = function()
							local selected = selectedPart()
							if selected then
								if selected:IsA("Model") then
									for _, part in pairs(selected:GetDescendants()) do
										if part:IsA("BasePart") then
											part.Anchored = not part.Anchored
										end
									end
								else
									selected.Anchored = not selected.Anchored
								end
							end
						end,
					},
					{ name = "Weld", icon = "copy.svg", callback = function() end },
				}, { scale = 0.8 })
			end,
		},
	},
}
