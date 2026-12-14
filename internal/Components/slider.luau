local UserInputService = game:GetService("UserInputService")
local GuiService = game:GetService("GuiService")

return function(ctx)
	local UI = ctx.UI
	local colors = UI.tokens.color
	local tooltipSmoothTowards = ctx.tooltipSmoothTowards

	function UI.slider(parent, position, size, minimum, maximum, value, callback, options)
		options = options or {}

		local colors = UI.tokens.color

		minimum = minimum or 0

		maximum = maximum or 1

		value = math.clamp(value or minimum, minimum, maximum)

		local step = options.step or 0

		local dragging = false

		local enabledState = options.enabled ~= false and options.disabled ~= true
		local invalidState = options.invalid == true

		local animate = options.animate ~= false
		local animationSpeed = options.animationSpeed or 20

		local displayValue = value

		local container = UI.create("TextButton", {

			Text = "",

			Position = position or UDim2.fromOffset(0, 0),

			Size = size or UDim2.fromOffset(160, UI.metrics.inputHeight),

			BackgroundColor3 = colors.panel,

			BackgroundTransparency = 1,

			BorderSizePixel = 0,

			Active = enabledState,
			Selectable = enabledState,
			InputSink = true,
			AutoButtonColor = false,
		}, parent)
		if UI.registerFocusable then UI.registerFocusable(container) end
		if UI.setAccessibleName then
			UI.setAccessibleName(container, options.accessibleLabel or options.label or "Value slider", options.accessibleHint or "Use the arrow keys or D-pad to change the value")
		end
		local focusStroke = UI.focusRing(container, {
			color = invalidState and (options.invalidColor or colors.error) or colors.focus,
			thickness = UI.metrics.ringWidth or 2,
		})

		local trackHeight = options.trackHeight or 4

		local track = UI.frame(
			container,
			UDim2.new(0, 0, 0.5, -math.floor(trackHeight / 2)),
			UDim2.new(1, 0, 0, trackHeight),
			options.trackColor or colors.input,
			math.floor(trackHeight / 2)
		)

		local fill = UI.frame(
			track,
			UDim2.fromOffset(0, 0),
			UDim2.new(0, 0, 1, 0),
			options.fillColor or colors.accent,
			math.floor(trackHeight / 2)
		)

		local knobSize = options.knobSize or 12

		local knob = UI.frame(
			container,
			UDim2.fromOffset(0, 0),
			UDim2.fromOffset(knobSize, knobSize),
			options.knobColor or colors.text,
			math.floor(knobSize / 2)
		)

		local knobStroke =
			UI.stroke(knob, options.knobBorderColor or colors.borderStrong, 1, options.knobBorderTransparency or 0)

		local function alphaFromValue(input)
			if maximum == minimum then
				return 0
			end

			return math.clamp((input - minimum) / (maximum - minimum), 0, 1)
		end

		local function redraw()
			local alpha = alphaFromValue(displayValue)

			fill.Size = UDim2.new(alpha, 0, 1, 0)
			fill.BackgroundColor3 = invalidState and (options.invalidColor or colors.error)
				or (options.fillColor or colors.accent)
			fill.BackgroundTransparency = enabledState and 0 or 0.45
			track.BackgroundTransparency = enabledState and 0 or 0.45
			knob.BackgroundTransparency = enabledState and 0 or 0.45
			if knobStroke then
				knobStroke.Color = invalidState and (options.invalidColor or colors.error)
					or (options.knobBorderColor or colors.borderStrong)
			end

			knob.Position = UDim2.new(alpha, -math.floor(knobSize / 2), 0.5, -math.floor(knobSize / 2))
		end

		local animTask = ctx.animations.newTask(function(dt)
			displayValue = tooltipSmoothTowards(displayValue, value, animationSpeed, dt)

			local finished = math.abs(displayValue - value) < 0.0005

			if finished then
				displayValue = value
			end

			redraw()

			return not finished
		end)

		local function stopAnimation()
			animTask:Stop()
		end

		local function snapVisual()
			stopAnimation()

			displayValue = value

			redraw()
		end

		local function wake()
			if not animate or dragging then
				snapVisual()

				return
			end

			animTask:Wake()
		end

		container.Destroying:Connect(stopAnimation)

		local function setFromPoint(pointX, silent)
			if not enabledState then
				return
			end
			local absolutePosition = track.AbsolutePosition

			local absoluteSize = track.AbsoluteSize

			if not absolutePosition or not absoluteSize or absoluteSize.X <= 0 then
				return
			end

			local alpha = math.clamp((pointX - absolutePosition.X) / absoluteSize.X, 0, 1)

			local newValue = minimum + (maximum - minimum) * alpha

			if step > 0 then
				newValue = math.floor((newValue - minimum) / step + 0.5) * step + minimum
			end

			newValue = math.clamp(newValue, minimum, maximum)

			if newValue == value then
				return
			end

			value = newValue
			displayValue = newValue

			redraw()

			if not silent and callback then
				callback(value)
			end
		end

		local function adjustFromKeyboard(direction)
			if not enabledState then
				return
			end
			local increment = step > 0 and step or (maximum - minimum) / 100
			if increment <= 0 then return end
			local nextValue = math.clamp(value + increment * direction, minimum, maximum)
			if step > 0 then
				nextValue = math.floor((nextValue - minimum) / step + 0.5) * step + minimum
				nextValue = math.clamp(nextValue, minimum, maximum)
			end
			if nextValue == value then return end
			value = nextValue
			displayValue = value
			redraw()
			if callback then callback(value) end
		end

		local keyboardConnection = UserInputService.InputBegan:Connect(function(input)
			if UserInputService:GetFocusedTextBox() then return end
			local selected
			pcall(function() selected = GuiService.SelectedObject end)
			if selected ~= container then return end
			local key = input.KeyCode
			if key == Enum.KeyCode.Left or key == Enum.KeyCode.Down or key == Enum.KeyCode.DPadLeft or key == Enum.KeyCode.DPadDown then
				adjustFromKeyboard(-1)
			elseif key == Enum.KeyCode.Right or key == Enum.KeyCode.Up or key == Enum.KeyCode.DPadRight or key == Enum.KeyCode.DPadUp then
				adjustFromKeyboard(1)
			end
		end)
		container.Destroying:Connect(function() keyboardConnection:Disconnect() end)

		container.MouseButton1Down:Connect(function(x)
			stopAnimation()

			dragging = true

			setFromPoint(x)
		end)

		container.MouseMoved:Connect(function(x)
			if not dragging then
				return
			end

			setFromPoint(x)
		end)

		container.MouseButton1Up:Connect(function(x)
			if dragging then
				setFromPoint(x)
			end

			dragging = false
		end)

		local touchBeganConnection = UserInputService.InputBegan:Connect(function(input)
			if input.UserInputType ~= Enum.UserInputType.Touch then
				return
			end

			if not UI.pointInside(container, input.Position) then
				return
			end

			stopAnimation()

			dragging = true

			setFromPoint(input.Position.X)
		end)

		local touchChangedConnection = UserInputService.InputChanged:Connect(function(input)
			if not dragging or input.UserInputType ~= Enum.UserInputType.Touch then
				return
			end

			setFromPoint(input.Position.X)
		end)

		local touchEndedConnection = UserInputService.InputEnded:Connect(function(input)
			if input.UserInputType ~= Enum.UserInputType.Touch then
				return
			end

			if dragging then
				setFromPoint(input.Position.X)
			end

			dragging = false
		end)

		container.Destroying:Connect(function()
			touchBeganConnection:Disconnect()
			touchChangedConnection:Disconnect()
			touchEndedConnection:Disconnect()
		end)

		local controller = {}

		function controller:GetValue()
			return value
		end

		function controller:SetEnabled(enabled)
			enabledState = enabled == true
			container.Active = enabledState
			container.Selectable = enabledState
			if not enabledState then
				dragging = false
			end
			redraw()
		end

		function controller:SetInvalid(invalid)
			invalidState = invalid == true
			focusStroke.Color = invalidState and (options.invalidColor or colors.error) or colors.focus
			redraw()
		end

		function controller:GetEnabled()
			return enabledState
		end

		function controller:GetInvalid()
			return invalidState
		end

		function controller:SetValue(newValue, silent, instant)
			value = math.clamp(newValue, minimum, maximum)

			if step > 0 then
				value = math.floor((value - minimum) / step + 0.5) * step + minimum
			end

			if instant then
				snapVisual()
			else
				wake()
			end

			if not silent and callback then
				callback(value)
			end
		end

		function controller:SetRange(newMinimum, newMaximum)
			minimum = newMinimum

			maximum = newMaximum

			value = math.clamp(value, minimum, maximum)

			snapVisual()
		end

		controller.frame = container

		controller.track = track

		controller.fill = fill

		controller.knob = knob

		redraw()

		return container, controller
	end
end
