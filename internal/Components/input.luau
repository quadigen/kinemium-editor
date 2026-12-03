local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

return function(ctx)
	local UI = ctx.UI
	local shared = ctx.shared
	local tooltipSmoothTowards = ctx.tooltipSmoothTowards

	local function ensureFocusWatcher()
		if shared.focusInputConnection then
			return
		end

		shared.focusInputConnection = UserInputService.InputBegan:Connect(function()
			task.defer(function()
				local ok, focused = pcall(function()
					return UserInputService:GetFocusedTextBox()
				end)

				if not ok or not focused then
					return
				end

				local watcher = shared.focusInputs and shared.focusInputs[focused]

				if watcher then
					watcher()
				end
			end)
		end)
	end

	UI.axisColors = {
		X = Color3.fromRGB(244, 92, 86),
		Y = Color3.fromRGB(115, 192, 101),
		Z = Color3.fromRGB(82, 139, 245),
	}

	function UI.prefixedInput(parent, prefix, position, size, options)
		options = options or {}
		local width = options.prefixWidth or (#prefix > 1 and 22 or 15)
		local cell = UI.create("Frame", {
			Name = "ComponentCell", Position = position, Size = size,
			BackgroundColor3 = options.color or UI.tokens.color.input,
			BorderSizePixel = 0, ClipsDescendants = true, Active = false,
		}, parent)
		local box, _, stroke = UI.input(cell, options.placeholder or "",
			UDim2.fromOffset(width, 0), UDim2.new(1, -width, 1, 0), options)
		box.BackgroundTransparency = 1
		-- One outer shape clips both the strip and the editable region.
		box:FindFirstChildOfClass("UISquircle").Parent = cell
		stroke.Parent = cell
		local color = options.prefixColor or UI.axisColors[prefix] or UI.tokens.color.muted
		local strip = UI.create("TextButton", {
			Name = "Prefix", Text = prefix, Position = UDim2.fromOffset(0, 0),
			Size = UDim2.new(0, width, 1, 0), BackgroundColor3 = color,
			BorderSizePixel = 0, AutoButtonColor = false, Active = true, InputSink = true,
			TextSize = options.textSize or UI.tokens.type.caption,
			TextColor3 = Color3.fromRGB(27, 31, 38),
		}, cell)
		if options.scrub then
			pcall(function()
				strip.MouseCursor = "ResizeEW"
			end)
		end
		-- Clicking without dragging still opens the editable text field.
		strip.Activated:Connect(function()
			if options.onPrefixClick and options.onPrefixClick() then
				return
			end
			box:CaptureFocus()
		end)
		return box, cell, strip
	end

	function UI.input(parent, placeholder, position, size, options)
		options = options or {}

		local field = UI.create("TextBox", {

			Position = position or UDim2.fromOffset(0, 0),

			Size = size or UDim2.fromOffset(100, UI.metrics.inputHeight),

			BackgroundColor3 = options.color or UI.tokens.color.input,

			BorderSizePixel = 0,

			Text = options.text or "",

			PlaceholderText = tostring(placeholder or ""),

			TextSize = options.textSize or UI.tokens.type.small,

			TextColor3 = options.textColor or UI.tokens.color.text,

			PlaceholderColor3 = options.placeholderColor or UI.tokens.color.muted,

			TextTransparency = options.textTransparency or 0,

			TextEditable = options.textEditable ~= false,

			ClearTextOnFocus = options.clearTextOnFocus == true,

			SelectAllOnFocus = options.selectAllOnFocus == true,

			MaxLength = options.maxLength or -1,

			CaretColor3 = options.caretColor or UI.tokens.color.accent,

			SelectionColor3 = options.selectionColor or UI.tokens.color.selection,

			SelectionTransparency = options.selectionTransparency or 0.65,

			FocusColor3 = options.focusColor or UI.tokens.color.focus,

			Active = true,

			InputSink = true,
			Selectable = true,
		}, parent)

		if UI.registerFocusable then
			UI.registerFocusable(field)
		end
		if UI.setAccessibleName then
			UI.setAccessibleName(field, options.accessibleLabel or placeholder or options.name, options.accessibleHint)
		end

		local squircle = Instance.new("UISquircle")
		squircle.Parent = field

		local stroke = UI.stroke(
			field,
			options.borderColor or UI.tokens.color.border,
			options.strokeThickness or 1,
			options.strokeTransparency or 0
		)

		local animate = options.animate ~= false
		local focusSpeed = options.focusSpeed or 16
		local focusTarget = 0
		local focusAlpha = 0
		local focusHeartbeat = nil
		local baseColor = stroke.Color
		local baseTransparency = stroke.Transparency

		local function focusColor()
			return options.focusColor or UI.tokens.color.focus
		end

		local function applyFocus()
			stroke.Color = baseColor:Lerp(focusColor(), focusAlpha)

			local targetTransparency = options.focusTransparency or 0

			stroke.Transparency = baseTransparency + (targetTransparency - baseTransparency) * focusAlpha
		end

		local function stopFocusAnimation()
			if focusHeartbeat then
				focusHeartbeat:Disconnect()
				focusHeartbeat = nil
			end
		end

		local function setFocus(target, snap)
			focusTarget = target

			if snap or not animate then
				stopFocusAnimation()

				focusAlpha = target

				applyFocus()

				return
			end

			if focusHeartbeat then
				return
			end

			focusHeartbeat = RunService.Heartbeat:Connect(function(dt)
				focusAlpha = tooltipSmoothTowards(focusAlpha, focusTarget, focusSpeed, dt)

				local finished = math.abs(focusAlpha - focusTarget) < 0.005

				if finished then
					focusAlpha = focusTarget
				end

				applyFocus()

				if finished then
					stopFocusAnimation()
				end
			end)
		end

		local function handleFocus()
			if focusTarget == 1 or not UI.isAlive(field) or not field:IsFocused() then
				return
			end

			if focusAlpha <= 0.001 then
				baseColor = stroke.Color
				baseTransparency = stroke.Transparency
			end

			setFocus(1, false)
		end

		shared.focusInputs[field] = handleFocus

		ensureFocusWatcher()

		field.FocusLost:Connect(function()
			setFocus(0, false)
		end)

		field.Destroying:Connect(function()
			shared.focusInputs[field] = nil

			stopFocusAnimation()
		end)

		return field, field, stroke
	end
end
