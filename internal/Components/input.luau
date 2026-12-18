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
			BackgroundTransparency = UI.variant("input") == "underline" and options.color == nil and 1 or 0,
			BorderSizePixel = 0, ClipsDescendants = true, Active = false,
		}, parent)
		local box, _, stroke = UI.input(cell, options.placeholder or "",
			UDim2.fromOffset(width, 0), UDim2.new(1, -width, 1, 0), options)
		box.BackgroundTransparency = 1
		-- One outer shape clips both the strip and the editable region.
		box:FindFirstChildOfClass("UISquircle").Parent = cell
		stroke.Parent = cell
		local color = options.prefixColor or UI.axisColors[prefix] or UI.tokens.color.muted
		local stripLuminance = 0.2126 * color.R + 0.7152 * color.G + 0.0722 * color.B
		local strip = UI.create("TextButton", {
			Name = "Prefix", Text = prefix, Position = UDim2.fromOffset(0, 0),
			Size = UDim2.new(0, width, 1, 0), BackgroundColor3 = color,
			BorderSizePixel = 0, AutoButtonColor = false, Active = true, InputSink = true,
			TextSize = options.textSize or UI.tokens.type.caption,
			TextColor3 = stripLuminance > 0.45 and Color3.fromRGB(20, 22, 26) or Color3.new(1, 1, 1),
		}, cell)
		if options.scrub then
			pcall(function()
				strip.MouseCursor = "ResizeEW"
			end)
		end
		-- Clicking without dragging still opens the editable text field.
		strip.Activated:Connect(function()
			if options.enabled == false or options.disabled == true then
				return
			end
			if options.onPrefixClick and options.onPrefixClick() then
				return
			end
			box:CaptureFocus()
		end)
		return box, cell, strip
	end

	function UI.input(parent, placeholder, position, size, options)
		options = options or {}

		local state = {
			enabled = options.enabled ~= false and options.disabled ~= true,
			invalid = options.invalid == true,
		}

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

			TextEditable = state.enabled and options.textEditable ~= false,

			ClearTextOnFocus = options.clearTextOnFocus == true,

			SelectAllOnFocus = options.selectAllOnFocus == true,

			MaxLength = options.maxLength or -1,

			CaretColor3 = options.caretColor or UI.tokens.color.accent,

			SelectionColor3 = options.selectionColor or UI.tokens.color.selection,

			SelectionTransparency = options.selectionTransparency or 0.65,

			FocusColor3 = options.focusColor or UI.tokens.color.focus,

			Active = state.enabled,

			InputSink = true,
			Selectable = state.enabled,
		}, parent)

		if UI.registerFocusable then
			UI.registerFocusable(field)
		end
		if UI.setAccessibleName then
			UI.setAccessibleName(field, options.accessibleLabel or placeholder or options.name, options.accessibleHint)
		end

		UI.corner(field, options.radius or UI.tokens.radius.sm, options.radius == nil and "sm" or nil)

		local stroke = UI.stroke(
			field,
			state.invalid and (options.invalidColor or UI.tokens.color.error)
				or (options.borderColor or UI.tokens.color.border),
			options.strokeThickness or (state.invalid and (UI.metrics.ringWidth or 2) or (UI.metrics.strokeWidth or 1)),
			options.strokeTransparency or (UI.variant("input") == "boxed" and 0 or 1)
		)

		local underline = UI.frame(field, UDim2.new(0, 2, 1, -2), UDim2.new(1, -4, 0, 2), UI.tokens.color.border, 0)
		underline.Name = "Underline"
		underline.Visible = false

		local animate = options.animate ~= false
		local focusSpeed = options.focusSpeed or 16
		local focusTarget = 0
		local focusAlpha = 0
		local baseColor = stroke.Color
		local baseTransparency = stroke.Transparency

		local function focusColor()
			if state.invalid then
				return options.invalidColor or UI.tokens.color.error
			end
			return options.focusColor or UI.tokens.color.focus
		end

		local function applyFocus()
			stroke.Color = baseColor:Lerp(focusColor(), focusAlpha)

			local targetTransparency = options.focusTransparency or 0

			if UI.variant("input") == "underline" then
				stroke.Transparency = 1
			else
				stroke.Transparency = baseTransparency + (targetTransparency - baseTransparency) * focusAlpha
			end

			underline.BackgroundColor3 = baseColor:Lerp(focusColor(), focusAlpha)
			underline.Visible = UI.variant("input") == "underline"
		end

		local function repaint()
			local colors = UI.tokens.color
			if state.invalid then
				baseColor = options.invalidColor or colors.error
			else
				baseColor = options.borderColor or colors.border
			end
			baseTransparency = options.strokeTransparency or (UI.variant("input") == "boxed" and 0 or 1)
			stroke.Thickness = options.strokeThickness
				or (state.invalid and (UI.metrics.ringWidth or 2) or (UI.metrics.strokeWidth or 1))
			field.TextEditable = state.enabled and options.textEditable ~= false
			field.Active = state.enabled
			field.Selectable = state.enabled
			if state.enabled then
				field.BackgroundTransparency = options.bgTransparency or (UI.variant("input") == "underline" and 1 or 0)
				field.TextColor3 = options.textColor or colors.text
			else
				field.BackgroundTransparency = (options.bgTransparency or 0) + 0.35
				field.TextColor3 = colors.muted
			end
			applyFocus()
		end

		local function applyInputVariant()
			local variant = UI.variant("input")

			if options.radius == nil then
				local corner = field:FindFirstChildOfClass("UISquircle") or field:FindFirstChildOfClass("UICorner")
				local radius = variant == "boxed" and UI.tokens.radius.sm
					or variant == "inset" and UI.tokens.radius.xs
					or 0
				UI.setCornerRadius(corner, radius)
			end

			applyFocus()
		end

		local focusTask = ctx.animations.newTask(function(dt)
			focusAlpha = tooltipSmoothTowards(focusAlpha, focusTarget, focusSpeed, dt)

			local finished = math.abs(focusAlpha - focusTarget) < 0.005

			if finished then
				focusAlpha = focusTarget
			end

			applyFocus()

			return not finished
		end)

		local function stopFocusAnimation()
			focusTask:Stop()
		end

		local function setFocus(target, snap)
			focusTarget = target

			if snap or not animate then
				stopFocusAnimation()

				focusAlpha = target

				applyFocus()

				return
			end

			focusTask:Wake()
		end

		local function handleFocus()
			if not state.enabled then
				return
			end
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
			focusTask:Destroy()
		end)

		local controller = { field = field, stroke = stroke }

		function controller.SetEnabled(enabled)
			state.enabled = enabled == true
			repaint()
		end

		function controller.SetInvalid(invalid)
			state.invalid = invalid == true
			repaint()
		end

		function controller.GetEnabled()
			return state.enabled
		end

		function controller.GetInvalid()
			return state.invalid
		end

		repaint()
		applyInputVariant()

		UI.registerLayoutRestyler(field, function()
			repaint()
			applyInputVariant()
		end)

		return field, field, stroke, controller
	end
end
