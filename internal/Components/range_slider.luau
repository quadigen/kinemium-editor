local UserInputService = game:GetService("UserInputService")
local GuiService = game:GetService("GuiService")

return function(ctx)
	local UI = ctx.UI
	local colors = UI.tokens.color
	local tooltipSmoothTowards = ctx.tooltipSmoothTowards

	function UI.rangeSlider(parent, position, size, minimum, maximum, low, high, callback, options)
		options = options or {}

		local colors = UI.tokens.color

		minimum = minimum or 0
		maximum = maximum or 1

		low = math.clamp(low or minimum, minimum, maximum)
		high = math.clamp(high or maximum, minimum, maximum)

		if low > high then
			low, high = high, low
		end

		local step = options.step or 0
		local dragging = nil

		local enabledState = options.enabled ~= false and options.disabled ~= true
		local invalidState = options.invalid == true

		local animate = options.animate ~= false
		local animationSpeed = options.animationSpeed or 18

		local displayLow, displayHigh = low, high

		local container = UI.create("TextButton", {
			Text = "",
			Position = position or UDim2.fromOffset(0, 0),
			Size = size or UDim2.fromOffset(160, UI.metrics.inputHeight),

			BackgroundTransparency = 1,
			BorderSizePixel = 0,

			Active = enabledState,
			Selectable = enabledState,
			InputSink = true,
			AutoButtonColor = false,
		}, parent)
		if UI.registerFocusable then UI.registerFocusable(container) end
		if UI.setAccessibleName then
			UI.setAccessibleName(container, options.accessibleLabel or options.label or "Value range", options.accessibleHint or "Use Left and Right to adjust the lower bound; Up and Down to adjust the upper bound")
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
			UDim2.fromOffset(0, trackHeight),
			options.fillColor or colors.accent,
			math.floor(trackHeight / 2)
		)

		local knobSize = options.knobSize or 12

		local lowKnob = UI.frame(
			container,
			UDim2.fromOffset(0, 0),
			UDim2.fromOffset(knobSize, knobSize),
			options.knobColor or colors.text,
			math.floor(knobSize / 2)
		)

		local highKnob = UI.frame(
			container,
			UDim2.fromOffset(0, 0),
			UDim2.fromOffset(knobSize, knobSize),
			options.knobColor or colors.text,
			math.floor(knobSize / 2)
		)

		local lowKnobStroke =
			UI.stroke(lowKnob, options.knobBorderColor or colors.borderStrong, 1, options.knobBorderTransparency or 0)
		local highKnobStroke =
			UI.stroke(highKnob, options.knobBorderColor or colors.borderStrong, 1, options.knobBorderTransparency or 0)

		local function alpha(value)
			if maximum == minimum then
				return 0
			end

			return math.clamp((value - minimum) / (maximum - minimum), 0, 1)
		end

		local function redraw()
			local lowAlpha = alpha(displayLow)
			local highAlpha = alpha(displayHigh)

			fill.Position = UDim2.new(lowAlpha, 0, 0, 0)
			fill.Size = UDim2.new(math.max(highAlpha - lowAlpha, 0), 0, 1, 0)
			fill.BackgroundColor3 = invalidState and (options.invalidColor or colors.error)
				or (options.fillColor or colors.accent)
			local dimTransparency = enabledState and 0 or 0.45
			fill.BackgroundTransparency = dimTransparency
			track.BackgroundTransparency = dimTransparency
			lowKnob.BackgroundTransparency = dimTransparency
			highKnob.BackgroundTransparency = dimTransparency
			local knobStrokeColor = invalidState and (options.invalidColor or colors.error)
				or (options.knobBorderColor or colors.borderStrong)
			lowKnobStroke.Color = knobStrokeColor
			highKnobStroke.Color = knobStrokeColor

			lowKnob.Position = UDim2.new(lowAlpha, -math.floor(knobSize / 2), 0.5, -math.floor(knobSize / 2))

			highKnob.Position = UDim2.new(highAlpha, -math.floor(knobSize / 2), 0.5, -math.floor(knobSize / 2))
		end

		local animTask = ctx.animations.newTask(function(dt)
			displayLow = tooltipSmoothTowards(displayLow, low, animationSpeed, dt)
			displayHigh = tooltipSmoothTowards(displayHigh, high, animationSpeed, dt)

			local finished = math.abs(displayLow - low) < 0.0005 and math.abs(displayHigh - high) < 0.0005

			if finished then
				displayLow, displayHigh = low, high
			end

			redraw()

			return not finished
		end)

		local function stopAnimation()
			animTask:Stop()
		end

		local function snapVisual()
			stopAnimation()

			displayLow, displayHigh = low, high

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

		local function valueFromPoint(x)
			local position = track.AbsolutePosition
			local absoluteSize = track.AbsoluteSize

			if not position or not absoluteSize or absoluteSize.X <= 0 then
				return nil
			end

			local a = math.clamp((x - position.X) / absoluteSize.X, 0, 1)
			local value = minimum + (maximum - minimum) * a

			if step > 0 then
				value = math.floor((value - minimum) / step + 0.5) * step + minimum
			end

			return math.clamp(value, minimum, maximum)
		end

		local function chooseKnob(x)
			local value = valueFromPoint(x)

			if value == nil then
				return
			end

			if math.abs(value - low) <= math.abs(value - high) then
				dragging = "low"
			else
				dragging = "high"
			end
		end

		local function updateFromPoint(x, silent)
			if not enabledState then
				return
			end
			local value = valueFromPoint(x)

			if value == nil then
				return
			end

			if dragging == "low" then
				low = math.min(value, high)
			elseif dragging == "high" then
				high = math.max(value, low)
			else
				return
			end

			displayLow, displayHigh = low, high

			redraw()

			if not silent and callback then
				callback(low, high)
			end
		end

		container.MouseButton1Down:Connect(function(x)
			stopAnimation()

			chooseKnob(x)

			if options.onBegin then
				options.onBegin()
			end

			updateFromPoint(x)
		end)

		container.MouseMoved:Connect(function(x)
			if dragging then
				updateFromPoint(x)
			end
		end)

		container.MouseButton1Up:Connect(function(x)
			if dragging then
				updateFromPoint(x)
			end

			dragging = nil

			if options.onEnd then
				options.onEnd()
			end
		end)

		local touchBeganConnection = UserInputService.InputBegan:Connect(function(input)
			if input.UserInputType ~= Enum.UserInputType.Touch then
				return
			end

			if not UI.pointInside(container, input.Position) then
				return
			end

			stopAnimation()

			chooseKnob(input.Position.X)

			if options.onBegin then
				options.onBegin()
			end

			updateFromPoint(input.Position.X)
		end)

		local touchChangedConnection = UserInputService.InputChanged:Connect(function(input)
			if not dragging or input.UserInputType ~= Enum.UserInputType.Touch then
				return
			end

			updateFromPoint(input.Position.X)
		end)

		local touchEndedConnection = UserInputService.InputEnded:Connect(function(input)
			if input.UserInputType ~= Enum.UserInputType.Touch then
				return
			end

			if dragging then
				updateFromPoint(input.Position.X)
			end

			dragging = nil

			if options.onEnd then
				options.onEnd()
			end
		end)

		container.Destroying:Connect(function()
			touchBeganConnection:Disconnect()
			touchChangedConnection:Disconnect()
			touchEndedConnection:Disconnect()
		end)

		local function adjustFromKeyboard(endpoint, direction)
			if not enabledState then
				return
			end
			local increment = step > 0 and step or (maximum - minimum) / 100
			if increment <= 0 then return end
			local current = endpoint == "low" and low or high
			local nextValue = math.clamp(current + increment * direction, minimum, maximum)
			if step > 0 then
				nextValue = math.floor((nextValue - minimum) / step + 0.5) * step + minimum
				nextValue = math.clamp(nextValue, minimum, maximum)
			end
			if endpoint == "low" then
				low = math.min(nextValue, high)
			else
				high = math.max(nextValue, low)
			end
			displayLow, displayHigh = low, high
			redraw()
			if callback then callback(low, high) end
		end

		local keyboardConnection = UserInputService.InputBegan:Connect(function(input)
			if UserInputService:GetFocusedTextBox() then return end
			local selected
			pcall(function() selected = GuiService.SelectedObject end)
			if selected ~= container then return end
			local key = input.KeyCode
			if key == Enum.KeyCode.Left or key == Enum.KeyCode.DPadLeft then
				adjustFromKeyboard("low", -1)
			elseif key == Enum.KeyCode.Right or key == Enum.KeyCode.DPadRight then
				adjustFromKeyboard("low", 1)
			elseif key == Enum.KeyCode.Up or key == Enum.KeyCode.DPadUp then
				adjustFromKeyboard("high", 1)
			elseif key == Enum.KeyCode.Down or key == Enum.KeyCode.DPadDown then
				adjustFromKeyboard("high", -1)
			end
		end)
		container.Destroying:Connect(function() keyboardConnection:Disconnect() end)

		local controller = {
			frame = container,
			track = track,
			fill = fill,
			lowKnob = lowKnob,
			highKnob = highKnob,
		}

		function controller:GetValues()
			return low, high
		end

		function controller:SetEnabled(enabled)
			enabledState = enabled == true
			container.Active = enabledState
			container.Selectable = enabledState
			if not enabledState then
				dragging = nil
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

		function controller:SetValues(newLow, newHigh, silent, instant)
			low = math.clamp(newLow, minimum, maximum)
			high = math.clamp(newHigh, minimum, maximum)

			if low > high then
				low, high = high, low
			end

			if instant then
				snapVisual()
			else
				wake()
			end

			if not silent and callback then
				callback(low, high)
			end
		end

		function controller:SetRange(newMinimum, newMaximum)
			minimum = newMinimum
			maximum = newMaximum

			low = math.clamp(low, minimum, maximum)
			high = math.clamp(high, minimum, maximum)

			snapVisual()
		end

		redraw()

		return container, controller
	end
end
