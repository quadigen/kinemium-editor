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

	local function paintButton(record, color, transparency)
		if not UI.isAlive(record.gui) then
			return
		end
		record.gui.BackgroundColor3 = color
		record.gui.BackgroundTransparency = transparency or record.bgTransparency or 0
	end

	local function fireButton(button, record)
		if not record or not record.enabled or record.destroyed then
			return
		end

		local cooldown = record.activationCooldown
		if cooldown == nil then
			cooldown = 0.25
		end
		local now = os.clock()
		if cooldown > 0 and record._lastActivatedAt ~= nil and now - record._lastActivatedAt < cooldown then
			return
		end
		record._lastActivatedAt = now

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
	end

	local function wireNativeButton(button, record, enableHovering)
		button.MouseEnter:Connect(function()
			if record.enabled and enableHovering then
				paintButton(record, record.hoverColor, record.hoverTransparency)
			end
		end)

		button.MouseLeave:Connect(function()
			if enableHovering and record.enabled then
				paintButton(record, record.color, record.bgTransparency)
			end
		end)

		button.MouseButton1Down:Connect(function()
			if not record.enabled then
				return
			end

			paintButton(record, record.pressedColor, record.pressedTransparency)
		end)

		button.MouseButton1Up:Connect(function(x, y)
			if not record.enabled then
				return
			end

			local point = Vector2.new(x, y)

			if enableHovering and pointInside(button, point) then
				paintButton(record, record.hoverColor, record.hoverTransparency)
			else
				paintButton(record, record.color, record.bgTransparency)
			end
		end)

		button.Activated:Connect(function()
			fireButton(button, record)
		end)
	end

	if not shared.keyboardActivationConnection then
		shared.keyboardActivationConnection = UserInputService.InputBegan:Connect(function(input, gameProcessed)
			if gameProcessed then
				return
			end
			if input.KeyCode ~= Enum.KeyCode.Return and input.KeyCode ~= Enum.KeyCode.KeypadEnter then
				return
			end
			if shared.activeDropdown or shared.activeContextMenu then
				return
			end
			if UserInputService:GetFocusedTextBox() then
				return
			end

			local selected
			pcall(function()
				selected = GuiService.SelectedObject
			end)
			if not selected then
				return
			end

			for _, record in ipairs(shared.buttons) do
				if record.gui == selected and not record.destroyed then
					fireButton(record.gui, record)
					break
				end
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

	function UI.focusRing(target, options)
		options = options or {}
		local ring = UI.stroke(
			target,
			options.color or UI.tokens.color.focus,
			options.thickness or UI.metrics.ringWidth or 2,
			1
		)
		ring.Name = "KeyboardFocusIndicator"
		target.SelectionGained:Connect(function()
			ring.Transparency = options.focusTransparency or 0
		end)
		target.SelectionLost:Connect(function()
			ring.Transparency = 1
		end)
		return ring
	end

	local function variantPalette(name, colors)
		if name == "primary" then
			return {
				bg = colors.accent,
				hover = colors.selectionHover,
				pressed = colors.pressed,
				text = colors.primaryForeground or colors.text,
				borderColor = colors.accent,
			}
		elseif name == "secondary" then
			return {
				bg = colors.secondary or colors.panelRaised,
				hover = colors.hover,
				pressed = colors.pressed,
				text = colors.secondaryForeground or colors.subtext,
				borderColor = colors.border,
			}
		elseif name == "outline" then
			return {
				bg = colors.panelRaised,
				hover = colors.hover,
				pressed = colors.pressed,
				text = colors.text,
				borderColor = colors.borderStrong or colors.border,
				bgTransparency = 1,
				hoverTransparency = 0.85,
				pressedTransparency = 0.7,
			}
		elseif name == "ghost" then
			return {
				bg = colors.panelRaised,
				hover = colors.hover,
				pressed = colors.pressed,
				text = colors.subtext,
				borderColor = colors.border,
				border = false,
				bgTransparency = 1,
				hoverTransparency = 0,
				pressedTransparency = 0,
			}
		elseif name == "destructive" then
			local destructive = colors.destructive or colors.error
			return {
				bg = destructive,
				hover = destructive:Lerp(Color3.new(1, 1, 1), 0.08),
				pressed = destructive:Lerp(Color3.new(0, 0, 0), 0.1),
				text = colors.destructiveForeground or colors.text,
				borderColor = destructive,
			}
		elseif name == "link" then
			return {
				bg = colors.panelRaised,
				hover = colors.panelRaised,
				pressed = colors.panelRaised,
				text = colors.accent,
				borderColor = colors.border,
				border = false,
				bgTransparency = 1,
				hoverTransparency = 1,
				pressedTransparency = 1,
			}
		end

		if name == nil then
			local themeVariant = UI.variant("button")

			if themeVariant == "flat" then
				return {
					bg = colors.surface,
					hover = colors.hover,
					pressed = colors.pressed,
					text = colors.text,
					borderColor = colors.border,
				}
			elseif themeVariant == "outline" then
				return {
					bg = colors.panelRaised,
					hover = colors.hover,
					pressed = colors.pressed,
					text = colors.text,
					borderColor = colors.border,
					bgTransparency = 1,
					hoverTransparency = 0,
					pressedTransparency = 0,
				}
			end
		end

		return {
			bg = colors.panelRaised,
			hover = colors.hover,
			pressed = colors.pressed,
			text = colors.subtext,
			borderColor = colors.border,
		}
	end

	local function sizePalette(name)
		local tokens = UI.tokens
		if name == "xs" then
			return { heightDelta = -6, textSize = tokens.type.caption, iconSize = 12, paddingX = tokens.space.sm }
		elseif name == "sm" then
			return { heightDelta = -2, textSize = tokens.type.small, iconSize = 14, paddingX = tokens.space.sm }
		elseif name == "lg" then
			return { heightDelta = 6, textSize = tokens.type.body, iconSize = 20, paddingX = tokens.space.lg }
		elseif name == "icon" then
			return { heightDelta = 0, textSize = tokens.type.small, iconSize = 16, paddingX = tokens.space.md }
		end

		return { heightDelta = 0, textSize = tokens.type.small, iconSize = 16, paddingX = tokens.space.md }
	end

	local function applyEnabledVisual(record)
		if not record or not UI.isAlive(record.gui) then
			return
		end

		local colors = UI.tokens.color

		if record.enabled then
			record.gui.BackgroundTransparency = record.bgTransparency or 0
			record.gui.BackgroundColor3 = record.color
			if record.label and UI.isAlive(record.label) then
				if record.state then
					record.label.TextColor3 = colors.text
				else
					record.label.TextColor3 = record.defaultTextColor or colors.subtext
				end
			end
			if record.iconFrame and UI.isAlive(record.iconFrame) then
				pcall(function()
					record.iconFrame.ImageTransparency = 0
				end)
			end
		else
			record.gui.BackgroundTransparency = math.min(1, (record.bgTransparency or 0) + 0.35)
			if record.label and UI.isAlive(record.label) then
				record.label.TextColor3 = colors.muted
			end
			if record.iconFrame and UI.isAlive(record.iconFrame) then
				pcall(function()
					record.iconFrame.ImageTransparency = 0.6
				end)
			end
		end
	end

	function UI.setButtonEnabled(record, enabled)
		if not record or record.destroyed or not UI.isAlive(record.gui) then
			return
		end

		record.enabled = enabled == true
		record.gui.Active = record.enabled
		record.gui.Selectable = record.enabled and record.selectable ~= false
		applyEnabledVisual(record)
	end

	function UI.button(parent, text, position, size, callback, options)
		options = options or {}

		local colors = UI.tokens.color
		local palette = variantPalette(options.variant, colors)
		local sizeName = type(options.size) == "string" and options.size or nil
		local sizeStyle = sizePalette(sizeName)
		local padding = options.paddingX or sizeStyle.paddingX or UI.tokens.space.md
		local enabled = options.enabled ~= false and options.loading ~= true
		local bgTransparency = options.bgTransparency
		if bgTransparency == nil then
			bgTransparency = palette.bgTransparency
		end

		local buttonHeight = UI.metrics.buttonHeight + (sizeStyle.heightDelta or 0)
		local effectiveSize = size
		if not effectiveSize then
			if sizeName == "icon" then
				effectiveSize = UDim2.fromOffset(buttonHeight, buttonHeight)
			else
				effectiveSize = UDim2.fromOffset(100, buttonHeight)
			end
		end

		local color = options.color or palette.bg

		local button = UI.create("TextButton", {
			Text = "",
			Position = position or UDim2.fromOffset(0, 0),
			Size = effectiveSize,
			BackgroundColor3 = color,
			BackgroundTransparency = bgTransparency,
			BorderSizePixel = 0,
			Active = enabled,
			Selectable = options.selectable ~= false and enabled,
			InputSink = true,
			AutoButtonColor = false,
		}, parent)

		UI.registerFocusable(button)

		local radius = options.radius
			or (
				options.variant == nil and UI.variant("button") ~= "filled" and UI.tokens.radius.xs
				or UI.tokens.radius.sm
			)

		if options.radius == nil or (radius and radius > 0) then
			UI.corner(button, radius, options.radius == nil and "sm" or nil)
		end

		local label = UI.label(
			button,
			text,
			UDim2.fromOffset(padding, options.textY or 3),
			UDim2.new(1, -padding * 2, 1, -(options.textY or 3)),
			options.textSize or sizeStyle.textSize or UI.tokens.type.small,
			options.textColor or palette.text
		)

		local iconFrame = nil
		local spinnerFrame = nil

		if options.icon or options.loading then
			local iconSize = options.iconSize or sizeStyle.iconSize or 16
			local basisHeight = UI.metrics.buttonHeight
			if effectiveSize and effectiveSize.Y.Offset and effectiveSize.Y.Offset > 0 then
				basisHeight = effectiveSize.Y.Offset
			end
			local iconY = math.floor((basisHeight - iconSize) / 2)

			if options.loading and UI.spinner then
				spinnerFrame = UI.spinner(
					button,
					UDim2.fromOffset(6, iconY),
					UDim2.fromOffset(iconSize, iconSize),
					{ color = options.textColor or palette.text }
				)
				label.Position = UDim2.fromOffset(iconSize + 12, options.textY or 3)
			elseif options.icon and options.iconPosition == "end" then
				iconFrame = UI.image(
					button,
					options.icon,
					UDim2.new(1, -6 - iconSize, 0, iconY),
					UDim2.fromOffset(iconSize, iconSize)
				)
				label.Size = UDim2.new(1, -(padding * 2) - iconSize - 6, 1, -(options.textY or 3))
			elseif options.icon then
				iconFrame = UI.image(
					button,
					options.icon,
					UDim2.fromOffset(6, iconY),
					UDim2.fromOffset(iconSize, iconSize)
				)
				label.Position = UDim2.fromOffset(iconSize + 12, options.textY or 3)
			end
		end

		local showBorder = options.border
		if showBorder == nil then
			showBorder = palette.border ~= false
		end

		if showBorder then
			UI.stroke(
				button,
				options.borderColor or palette.borderColor or colors.border,
				1,
				options.borderTransparency or 0
			)
		end

		-- Keep keyboard/gamepad focus distinct from pointer hover and selection.
		UI.focusRing(button, {
			color = options.focusColor or colors.focus,
			thickness = options.focusThickness or UI.metrics.ringWidth or 2,
			focusTransparency = options.focusTransparency,
		})

		if UI.setAccessibleName then
			UI.setAccessibleName(button, options.accessibleLabel or text, options.accessibleHint)
		end

		local record = {

			gui = button,

			label = label,

			defaultTextColor = options.textColor or palette.text,

			callback = callback or function() end,

			color = color,

			defaultColor = color,

			hoverColor = options.hoverColor or palette.hover,

			defaultHoverColor = options.hoverColor or palette.hover,

			pressedColor = options.pressedColor or palette.pressed,

			bgTransparency = bgTransparency,

			hoverTransparency = palette.hoverTransparency,

			pressedTransparency = palette.pressedTransparency,

			selectable = options.selectable,

			iconFrame = iconFrame,

			spinner = spinnerFrame,

			variant = options.variant,

			sizeName = sizeName,

			loading = options.loading == true,

			activationCooldown = options.activationCooldown,

			enabled = enabled,

			themeDefault = options.variant == nil
				and options.color == nil
				and options.hoverColor == nil
				and options.pressedColor == nil
				and options.textColor == nil,

			explicitRadius = options.radius ~= nil,
		}

		table.insert(shared.buttons, record)

		wireNativeButton(button, record, options.hoveringEnabled ~= false)

		if not enabled then
			applyEnabledVisual(record)
		end

		if options.selected then
			UI.setButtonState(record, "selected")
		end

		return button, label, record
	end

	if not shared.buttonLayoutConnection then
		shared.buttonLayoutConnection = UI.onThemeChanged(function()
			local palette = variantPalette(nil, UI.tokens.color)
			local buttonVariant = UI.variant("button")

			for _, record in ipairs(shared.buttons) do
				if record.themeDefault and not record.destroyed and UI.isAlive(record.gui) then
					record.defaultColor = palette.bg
					record.defaultHoverColor = palette.hover
					record.pressedColor = palette.pressed
					record.bgTransparency = palette.bgTransparency
					record.hoverTransparency = palette.hoverTransparency
					record.pressedTransparency = palette.pressedTransparency
					record.defaultTextColor = palette.text

					local stroke = record.gui:FindFirstChildOfClass("UIStroke")
					if stroke and palette.borderColor then
						stroke.Color = palette.borderColor
					end

					if not record.explicitRadius then
						local corner = record.gui:FindFirstChildOfClass("UISquircle")
							or record.gui:FindFirstChildOfClass("UICorner")
						UI.setCornerRadius(
							corner,
							buttonVariant == "filled" and UI.tokens.radius.sm or UI.tokens.radius.xs
						)
					end

					if not record.state then
						record.color = record.defaultColor
						record.hoverColor = record.defaultHoverColor
						record.gui.BackgroundColor3 = record.color
						record.gui.BackgroundTransparency = record.bgTransparency or 0

						if record.label and UI.isAlive(record.label) then
							record.label.TextColor3 = palette.text
						end
					end
				end
			end
		end)
	end
end
