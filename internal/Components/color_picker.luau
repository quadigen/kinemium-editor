return function(ctx)
	local UI = ctx.UI
	local colors = UI.tokens.color
	local UserInputService = game:GetService("UserInputService")
	local GuiService = game:GetService("GuiService")

	function UI.colorPicker(parent, position, size, initialColor, callback, options)
		options = options or {}
		local colors = UI.tokens.color

		local picker = UI.frame(parent, position, size or UDim2.fromOffset(226, 286), colors.panel, UI.tokens.radius.md)
		picker.Name = "ColorPicker"
		picker.ZIndex = 100000
		picker.BackgroundTransparency = 0.5
		picker.BackgroundColor3 = Color3.new(0, 0, 0)
		UI.stroke(picker, colors.borderStrong, 1, 0)
		if options.backdrop == true then
			UI.backdrop(picker, options.backdropProperties)
		end

		local title = UI.label(
			picker,
			"Color",
			UDim2.fromOffset(10, 7),
			UDim2.new(1, -20, 0, 18),
			UI.tokens.type.small,
			colors.text
		)
		title.TextXAlignment = Enum.TextXAlignment.Left

		local color = initialColor or Color3.new(1, 1, 1)
		-- HSV colors have fractional channels; %X requires integer byte values.
		local function colorChannelToByte(channel)
			return math.floor(math.clamp(channel, 0, 1) * 255 + 0.5)
		end
		local function colorToHex(value)
			return string.format(
				"#%02X%02X%02X",
				colorChannelToByte(value.R),
				colorChannelToByte(value.G),
				colorChannelToByte(value.B)
			)
		end
		local hue, saturation, value = color:ToHSV()
		local draggingSquare, draggingHue = false, false
		local redraw

		local square = UI.frame(
			picker,
			UDim2.fromOffset(10, 30),
			UDim2.new(1, -20, 0, 142),
			Color3.fromHSV(hue, 1, 1),
			UI.tokens.radius.xs
		)
		square.ClipsDescendants = true
		local saturationLayer = UI.frame(square, UDim2.fromScale(0, 0), UDim2.fromScale(1, 1), Color3.new(1, 1, 1), 0)
		UI.create("UIGradient", {
			Color = ColorSequence.new(Color3.new(1, 1, 1)),
			Transparency = NumberSequence.new(0, 1),
			Rotation = 0,
		}, saturationLayer)
		local valueLayer = UI.frame(square, UDim2.fromScale(0, 0), UDim2.fromScale(1, 1), Color3.new(0, 0, 0), 0)
		UI.create("UIGradient", {
			Color = ColorSequence.new(Color3.new(1, 1, 1)),
			Transparency = NumberSequence.new(1, 0),
			Rotation = 90,
		}, valueLayer)
		local squareInput = UI.create("TextButton", {
			Text = "",
			Position = UDim2.fromScale(0, 0),
			Size = UDim2.fromScale(1, 1),
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			AutoButtonColor = false,
			Active = true,
			Selectable = true,
			InputSink = true,
		}, square)
		if UI.registerFocusable then UI.registerFocusable(squareInput) end
		if UI.setAccessibleName then
			UI.setAccessibleName(squareInput, "Adjust saturation and brightness", "Use the arrow keys or D-pad")
		end
		local squareFocus = UI.stroke(squareInput, colors.focus, 2, 1)
		squareInput.SelectionGained:Connect(function() squareFocus.Transparency = 0 end)
		squareInput.SelectionLost:Connect(function() squareFocus.Transparency = 1 end)
		local squareCursor = UI.frame(square, UDim2.fromOffset(0, 0), UDim2.fromOffset(12, 12), Color3.new(1, 1, 1), 6)
		UI.stroke(squareCursor, Color3.new(0, 0, 0), 1, 0)

		local hueBar = UI.frame(
			picker,
			UDim2.fromOffset(10, 180),
			UDim2.new(1, -20, 0, 14),
			Color3.new(1, 1, 1),
			UI.tokens.radius.xs
		)
		UI.create("UIGradient", {
			Color = ColorSequence.new({
				ColorSequenceKeypoint.new(0, Color3.fromRGB(255, 0, 0)),
				ColorSequenceKeypoint.new(1 / 6, Color3.fromRGB(255, 255, 0)),
				ColorSequenceKeypoint.new(2 / 6, Color3.fromRGB(0, 255, 0)),
				ColorSequenceKeypoint.new(3 / 6, Color3.fromRGB(0, 255, 255)),
				ColorSequenceKeypoint.new(4 / 6, Color3.fromRGB(0, 0, 255)),
				ColorSequenceKeypoint.new(5 / 6, Color3.fromRGB(255, 0, 255)),
				ColorSequenceKeypoint.new(1, Color3.fromRGB(255, 0, 0)),
			}),
			Rotation = 0,
		}, hueBar)
		local hueInput = UI.create("TextButton", {
			Text = "",
			Position = UDim2.fromScale(0, 0),
			Size = UDim2.fromScale(1, 1),
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			AutoButtonColor = false,
			Active = true,
			Selectable = true,
			InputSink = true,
		}, hueBar)
		if UI.registerFocusable then UI.registerFocusable(hueInput) end
		if UI.setAccessibleName then
			UI.setAccessibleName(hueInput, "Adjust hue", "Use Left and Right or the D-pad")
		end
		local hueFocus = UI.stroke(hueInput, colors.focus, 2, 1)
		hueInput.SelectionGained:Connect(function() hueFocus.Transparency = 0 end)
		hueInput.SelectionLost:Connect(function() hueFocus.Transparency = 1 end)
		local hueCursor = UI.frame(hueBar, UDim2.fromOffset(0, -2), UDim2.fromOffset(4, 18), colors.text, 2)

		local hexLabel =
			UI.label(picker, "HEX", UDim2.fromOffset(10, 208), UDim2.fromOffset(28, 20), 11, colors.subtext)
		hexLabel.TextXAlignment = Enum.TextXAlignment.Left
		local hexInput = UI.input(picker, "#FFFFFF", UDim2.fromOffset(42, 205), UDim2.new(1, -52, 0, 24), {
			text = colorToHex(color),
			maxLength = 7,
			textSize = 12,
		})
		local function applyHex()
			local raw = string.gsub(hexInput.Text, "#", "")
			if #raw == 6 then
				local red, green, blue =
					tonumber(string.sub(raw, 1, 2), 16),
					tonumber(string.sub(raw, 3, 4), 16),
					tonumber(string.sub(raw, 5, 6), 16)
				if red and green and blue then
					color = Color3.fromRGB(red, green, blue)
					hue, saturation, value = color:ToHSV()
					redraw()
					if callback then
						callback(color)
					end
				end
			end
		end
		hexInput.FocusLost:Connect(function()
			applyHex()
		end)

		local swatches = UI.frame(picker, UDim2.fromOffset(10, 240), UDim2.new(1, -20, 0, 34), colors.panel, 0)
		swatches.BackgroundTransparency = 1

		local presetColors = {
			Color3.fromRGB(255, 255, 255),
			Color3.fromRGB(0, 0, 0),
			Color3.fromRGB(231, 76, 60),
			Color3.fromRGB(241, 196, 15),
			Color3.fromRGB(46, 204, 113),
			Color3.fromRGB(52, 152, 219),
			Color3.fromRGB(155, 89, 182),
			Color3.fromRGB(149, 165, 166),
		}

		redraw = function()
			square.BackgroundColor3 = Color3.fromHSV(hue, 1, 1)
			squareCursor.Position = UDim2.new(saturation, -6, 1 - value, -6)
			hueCursor.Position = UDim2.new(hue, -2, 0, -2)
			hexInput.Text = colorToHex(color)
		end

		local function updateColor(notify)
			color = Color3.fromHSV(hue, saturation, value)
			redraw()
			if notify and callback then
				callback(color)
			end
		end

		local function setSquareFromPoint(x, y)
			local p, s = square.AbsolutePosition, square.AbsoluteSize
			if not p or not s or s.X <= 0 or s.Y <= 0 then
				return
			end
			saturation = math.clamp((x - p.X) / s.X, 0, 1)
			value = 1 - math.clamp((y - p.Y) / s.Y, 0, 1)
			updateColor(true)
		end

		local function setHueFromPoint(x)
			local p, s = hueBar.AbsolutePosition, hueBar.AbsoluteSize
			if not p or not s or s.X <= 0 then
				return
			end
			hue = math.clamp((x - p.X) / s.X, 0, 1)
			updateColor(true)
		end

		local keyboardConnection = UserInputService.InputBegan:Connect(function(input)
			if UserInputService:GetFocusedTextBox() then return end
			local selected
			pcall(function() selected = GuiService.SelectedObject end)
			local key = input.KeyCode
			local left = key == Enum.KeyCode.Left or key == Enum.KeyCode.DPadLeft
			local right = key == Enum.KeyCode.Right or key == Enum.KeyCode.DPadRight
			local up = key == Enum.KeyCode.Up or key == Enum.KeyCode.DPadUp
			local down = key == Enum.KeyCode.Down or key == Enum.KeyCode.DPadDown

			if selected == squareInput then
				if left then saturation = math.max(0, saturation - 0.01)
				elseif right then saturation = math.min(1, saturation + 0.01)
				elseif up then value = math.min(1, value + 0.01)
				elseif down then value = math.max(0, value - 0.01)
				else return end
			elseif selected == hueInput then
				if left then hue = math.max(0, hue - 0.01)
				elseif right then hue = math.min(1, hue + 0.01)
				else return end
			else
				return
			end
			updateColor(true)
		end)
		picker.Destroying:Connect(function()
			keyboardConnection:Disconnect()
		end)

		squareInput.MouseButton1Down:Connect(function(x, y)
			draggingSquare = true
			setSquareFromPoint(x, y)
		end)
		squareInput.MouseMoved:Connect(function(x, y)
			if draggingSquare then
				setSquareFromPoint(x, y)
			end
		end)
		squareInput.MouseButton1Up:Connect(function()
			draggingSquare = false
		end)
		hueInput.MouseButton1Down:Connect(function(x)
			draggingHue = true
			setHueFromPoint(x)
		end)
		hueInput.MouseMoved:Connect(function(x)
			if draggingHue then
				setHueFromPoint(x)
			end
		end)
		hueInput.MouseButton1Up:Connect(function()
			draggingHue = false
		end)
		for index, preset in ipairs(presetColors) do
			local swatchButton = UI.create("TextButton", {
				Text = "",
				Position = UDim2.fromOffset((index - 1) * 25, 0),
				Size = UDim2.fromOffset(20, 20),
				BackgroundColor3 = preset,
				BorderSizePixel = 0,
				AutoButtonColor = false,
				Active = true,
				Selectable = true,
				InputSink = true,
			}, swatches)
			if UI.registerFocusable then UI.registerFocusable(swatchButton) end
			if UI.setAccessibleName then
				UI.setAccessibleName(swatchButton, "Set color to " .. colorToHex(preset))
			end
			local swatchFocus = UI.stroke(swatchButton, colors.focus, 2, 1)
			swatchButton.SelectionGained:Connect(function() swatchFocus.Transparency = 0 end)
			swatchButton.SelectionLost:Connect(function() swatchFocus.Transparency = 1 end)
			UI.corner(swatchButton, 2)
			swatchButton.Activated:Connect(function()
				color = preset
				hue, saturation, value = color:ToHSV()
				redraw()
				if callback then
					callback(color)
				end
			end)
		end

		local function setZIndex()
			for _, child in ipairs(picker:GetDescendants()) do
				if child:IsA("GuiObject") then
					child.ZIndex = 100001
				end
			end
		end
		setZIndex()
		redraw()

		local controller = { frame = picker }
		function controller:GetColor()
			return color
		end
		function controller:SetColor(nextColor, silent)
			color = nextColor or Color3.new(1, 1, 1)
			hue, saturation, value = color:ToHSV()
			redraw()
			if not silent and callback then
				callback(color)
			end
		end

		picker.Visible = false
		return picker, controller
	end
end
