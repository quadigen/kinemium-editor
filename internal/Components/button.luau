return function(ctx)
	local UI = ctx.UI
	local shared = ctx.shared
	local colors = UI.tokens.color
	local pointInside = UI.pointInside
	local GuiService = game:GetService("GuiService")
	local UserInputService = game:GetService("UserInputService")

	function UI.registerFocusable(target)
		if target == nil then return nil end
		shared.focusables = shared.focusables or {}
		if table.find(shared.focusables, target) then return target end

		table.insert(shared.focusables, target)
		target.Destroying:Connect(function()
			local index = table.find(shared.focusables, target)
			if index then table.remove(shared.focusables, index) end
		end)
		return target
	end

	-- Provide a predictable keyboard path even when a screen has no explicit
	-- GuiService navigation graph. Multiline editors keep Tab for indentation.
	if not shared.keyboardNavigationConnection then
		shared.keyboardNavigationConnection = UserInputService.InputBegan:Connect(function(input, gameProcessed)
			if input.KeyCode ~= Enum.KeyCode.Tab then
				return
			end

			local focused = UserInputService:GetFocusedTextBox()
			if focused then
				-- Code editors own Tab (indent, accept suggestion) even though they
				-- do not set MultiLine.
				local ok, keepsTab = pcall(function() return focused.MultiLine or focused.CodeEditor end)
				if ok and keepsTab then return end
				focused:ReleaseFocus()
			elseif gameProcessed then
				return
			end

			local candidates = {}
			for _, target in ipairs(shared.focusables or {}) do
				if UI.isAlive(target) and target.Selectable and target.Active and ctx.isVisible(target) then
					table.insert(candidates, target)
				end
			end
			local activePrompt = shared.activePrompt
			if activePrompt and activePrompt.open and activePrompt.screenGui then
				local trapped = {}
				for _, target in ipairs(candidates) do
					if target:IsDescendantOf(activePrompt.screenGui) then
						table.insert(trapped, target)
					end
				end

				if #trapped > 0 then
					candidates = trapped
				end
			end

			table.sort(candidates, function(a, b)
				local pa = a.AbsolutePosition or Vector2.new(0, 0)
				local pb = b.AbsolutePosition or Vector2.new(0, 0)

				if pa.Y ~= pb.Y then
					return pa.Y < pb.Y
				end

				return pa.X < pb.X
			end)

			if #candidates == 0 then return end

			local selected
			pcall(function() selected = GuiService.SelectedObject end)
			local current = focused or selected
			local index = table.find(candidates, current)
			local backwards = UserInputService:IsKeyDown(Enum.KeyCode.LeftShift)
				or UserInputService:IsKeyDown(Enum.KeyCode.RightShift)
			if index == nil then
				index = backwards and (#candidates + 1) or 0
			end
			index = backwards
				and ((index - 2) % #candidates) + 1
				or (index % #candidates) + 1
			local nextTarget = candidates[index]
			if nextTarget:IsA("TextBox") then
				pcall(function() GuiService.SelectedObject = nil end)
				nextTarget:CaptureFocus()
			else
				pcall(function() GuiService.SelectedObject = nextTarget end)
			end
		end)
	end

	local closeActiveDropdown = function(instant, nextSelection)
		if UI.closeDropdown then
			UI.closeDropdown(instant, nextSelection)
		end
	end

	local function wireNativeButton(button, record, enableHovering)
		button.MouseEnter:Connect(function()
			if record.enabled and enableHovering then
				button.BackgroundColor3 = record.hoverColor
			end
		end)

		button.MouseLeave:Connect(function()
			if enableHovering then
				button.BackgroundColor3 = record.color
			end
		end)

		button.MouseButton1Down:Connect(function()
			if not record.enabled then
				return
			end

			button.BackgroundColor3 = record.pressedColor
		end)

		button.MouseButton1Up:Connect(function(x, y)
			if not record.enabled then
				button.BackgroundColor3 = record.color
				return
			end

			local point = Vector2.new(x, y)

			if enableHovering and pointInside(button, point) then
				button.BackgroundColor3 = record.hoverColor
			else
				button.BackgroundColor3 = record.color
			end
		end)

		button.Activated:Connect(function()
			if not record.enabled then
				return
			end

			local active = shared.activeDropdown

			if active and closeActiveDropdown and active.closeOnOutsideClick ~= false then
				local insideButton = button == active.button or button:IsDescendantOf(active.button)

				local insideMenu = active.menu and (button == active.menu or button:IsDescendantOf(active.menu))

				if not insideButton and not insideMenu then
					closeActiveDropdown(false, button)
				end
			end

			if record["callback"] and type(record["callback"]) == "function" then
				record["callback"]()
			end
		end)
	end

	function UI.setButtonState(record, state)
		if not record or record.destroyed or not UI.isAlive(record.gui) then
			return
		end

		local colors = UI.tokens.color

		if state == "selected" then
			record.state = "selected"
			record.color, record.hoverColor = colors.selection, colors.selectionHover
		elseif state == "accent" then
			record.state = "accent"
			record.color, record.hoverColor = colors.accentSoft, colors.accent
		else
			record.state = nil
			record.color, record.hoverColor = record.defaultColor, record.defaultHoverColor
		end

		record.gui.BackgroundColor3 = record.color

		if record.label and UI.isAlive(record.label) then
			if record.state then
				record.label.TextColor3 = colors.text
			else
				record.label.TextColor3 = record.defaultTextColor or colors.subtext
			end

			pcall(function()
				local font = UI.tokens.font
				record.label.FontFace = Font.new(
					font.family,
					record.state and Enum.FontWeight.Bold or font.weight,
					font.style
				)
			end)
		end
	end

	function UI.button(parent, text, position, size, callback, options)
		options = options or {}

		local colors, padding = UI.tokens.color, options.paddingX or UI.tokens.space.md

		local color = options.color or colors.panelRaised

		local button = UI.create("TextButton", {
			Text = "",
			Position = position or UDim2.fromOffset(0, 0),
			Size = size or UDim2.fromOffset(100, UI.metrics.buttonHeight),
			BackgroundColor3 = color,
			BackgroundTransparency = options.bgTransparency,
			BorderSizePixel = 0,
			Active = options.enabled ~= false,
			Selectable = options.selectable ~= false and options.enabled ~= false,
			InputSink = true,
			AutoButtonColor = false,
		}, parent)

		UI.registerFocusable(button)

		local radius = options.radius or UI.tokens.radius.sm

		if options.radius == nil or (radius and radius > 0) then
			UI.corner(button, radius, options.radius == nil and "sm" or nil)
		end

		local label = UI.label(
			button,
			text,
			UDim2.fromOffset(padding, options.textY or 3),
			UDim2.new(1, -padding * 2, 1, -(options.textY or 3)),
			options.textSize or UI.tokens.type.small,
			options.textColor or colors.subtext
		)

		if options.icon then
			local iconSize = options.iconSize or 16

			UI.image(
				button,
				options.icon,
				UDim2.fromOffset(6, math.floor((((size and size.Y.Offset) or UI.metrics.buttonHeight) - iconSize) / 2)),
				UDim2.fromOffset(iconSize, iconSize)
			)

			label.Position = UDim2.fromOffset(iconSize + 12, options.textY or 3)
		end

		if options.border ~= false then
			UI.stroke(button, options.borderColor or colors.border, 1, options.borderTransparency or 0)
		end

		-- Keep keyboard/gamepad focus distinct from pointer hover and selection.
		local focusStroke = UI.stroke(button, options.focusColor or colors.focus, options.focusThickness or 2, 1)
		focusStroke.Name = "KeyboardFocusIndicator"
		button.SelectionGained:Connect(function()
			focusStroke.Transparency = options.focusTransparency or 0
		end)
		button.SelectionLost:Connect(function()
			focusStroke.Transparency = 1
		end)

		if UI.setAccessibleName then
			UI.setAccessibleName(button, options.accessibleLabel or text, options.accessibleHint)
		end

		local record = {

			gui = button,

			label = label,

			defaultTextColor = options.textColor,

			callback = callback or function() end,

			color = color,

			defaultColor = color,

			hoverColor = options.hoverColor or colors.hover,

			defaultHoverColor = options.hoverColor or colors.hover,

			pressedColor = options.pressedColor or colors.pressed,

			enabled = options.enabled ~= false,
		}

		table.insert(shared.buttons, record)

		wireNativeButton(button, record, options.hoveringEnabled ~= false)

		if options.selected then
			UI.setButtonState(record, "selected")
		end

		return button, label, record
	end
end
