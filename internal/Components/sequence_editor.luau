local UserInputService = game:GetService("UserInputService")

return function(ctx)
	local UI = ctx.UI
	local colors = UI.tokens.color
	local tokens = UI.tokens

	local function clamp01(value)
		return math.clamp(value, 0, 1)
	end

	local function formatNumber(value)
		if value == nil then
			return ""
		end
		if math.abs(value) < 0.000001 then
			value = 0
		end
		return string.format("%.6g", value)
	end

	local function isFiniteNumber(value)
		return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
	end

	local nextKeypointId = 0

	local function makeKeypoint(time, value, envelope, color)
		nextKeypointId += 1
		return {
			Id = nextKeypointId,
			Time = clamp01(time or 0),
			Value = value or 0,
			Envelope = math.max(0, envelope or 0),
			Color = color or Color3.new(1, 1, 1),
		}
	end

	local function sortKeypoints(list, subject)
		table.sort(list, function(a, b)
			if a.Time == b.Time then
				return (a.Id or 0) < (b.Id or 0)
			end
			return a.Time < b.Time
		end)
		if subject then
			for index, keypoint in ipairs(list) do
				if keypoint == subject then
					return index
				end
			end
		end
		return nil
	end

	local function normalize(initialValue, isColor)
		local result = {}
		local keypoints
		pcall(function()
			keypoints = initialValue and initialValue.Keypoints
		end)
		if type(keypoints) == "table" then
			for _, keypoint in ipairs(keypoints) do
				if isColor then
					table.insert(result, makeKeypoint(keypoint.Time, 0, 0, keypoint.Value))
				else
					table.insert(result, makeKeypoint(keypoint.Time, keypoint.Value, keypoint.Envelope))
				end
			end
		end
		if #result == 0 then
			if isColor then
				table.insert(result, makeKeypoint(0, 0, 0, Color3.new(1, 1, 1)))
				table.insert(result, makeKeypoint(1, 0, 0, Color3.new(0, 0, 0)))
			else
				table.insert(result, makeKeypoint(0, 0, 0))
				table.insert(result, makeKeypoint(1, 1, 0))
			end
			return result
		end
		sortKeypoints(result, nil)
		local first = result[1]
		if first.Time > 0 then
			table.insert(result, 1, makeKeypoint(0, first.Value, first.Envelope, first.Color))
		end
		local last = result[#result]
		if last.Time < 1 then
			table.insert(result, makeKeypoint(1, last.Value, last.Envelope, last.Color))
		end
		result[1].Time = 0
		result[#result].Time = 1
		return result
	end

	local function buildValue(isColor, keypoints)
		local sorted = {}
		for index, keypoint in ipairs(keypoints) do
			sorted[index] = keypoint
		end
		sortKeypoints(sorted, nil)
		local list = {}
		if isColor then
			for _, keypoint in ipairs(sorted) do
				table.insert(list, ColorSequenceKeypoint.new(clamp01(keypoint.Time), keypoint.Color))
			end
			return ColorSequence.new(list)
		end
		for _, keypoint in ipairs(sorted) do
			table.insert(
				list,
				NumberSequenceKeypoint.new(clamp01(keypoint.Time), keypoint.Value, math.max(0, keypoint.Envelope or 0))
			)
		end
		return NumberSequence.new(list)
	end

	local function sampleNumber(keypoints, time)
		for index = 1, #keypoints - 1 do
			local a, b = keypoints[index], keypoints[index + 1]
			if time <= b.Time or index == #keypoints - 1 then
				local span = b.Time - a.Time
				local alpha = span > 0 and math.clamp((time - a.Time) / span, 0, 1) or 0
				return a.Value + (b.Value - a.Value) * alpha,
					math.max(0, (a.Envelope or 0) + ((b.Envelope or 0) - (a.Envelope or 0)) * alpha)
			end
		end
		local only = keypoints[#keypoints]
		return only.Value, math.max(0, only.Envelope or 0)
	end

	local function sampleColor(keypoints, time)
		for index = 1, #keypoints - 1 do
			local a, b = keypoints[index], keypoints[index + 1]
			if time <= b.Time or index == #keypoints - 1 then
				local span = b.Time - a.Time
				local alpha = span > 0 and math.clamp((time - a.Time) / span, 0, 1) or 0
				return a.Color:Lerp(b.Color, alpha)
			end
		end
		return keypoints[#keypoints].Color
	end

	local function drawLine(parent, x1, y1, x2, y2, thickness, color, transparency, zIndex)
		local dx, dy = x2 - x1, y2 - y1
		local length = math.sqrt(dx * dx + dy * dy)
		if length < 0.01 then
			return
		end
		UI.create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromOffset((x1 + x2) / 2, (y1 + y2) / 2),
			Size = UDim2.fromOffset(length + 0.5, thickness),
			Rotation = math.deg(math.atan2(dy, dx)),
			BackgroundColor3 = color,
			BackgroundTransparency = transparency or 0,
			BorderSizePixel = 0,
			ZIndex = zIndex,
		}, parent)
	end

	local function setZIndex(root, zIndex)
		root.ZIndex = zIndex
		for _, descendant in ipairs(root:GetDescendants()) do
			if descendant:IsA("GuiObject") then
				descendant.ZIndex = zIndex
			end
		end
	end

	function UI.sequenceEditor(parent, position, size, initialValue, options)
		options = options or {}
		local isColor = options.isColor == true
		local baseZIndex = options.zIndex or 100000
		local childZIndex = baseZIndex + 1
		local editorWidth = 336
		local editorHeight = isColor and 196 or 260

		local frame = UI.frame(
			parent,
			position or UDim2.fromOffset(0, 0),
			size or UDim2.fromOffset(editorWidth, editorHeight),
			colors.panelRaised,
			tokens.radius.md
		)
		frame.Name = "SequenceEditor"
		frame.ZIndex = baseZIndex
		frame.Active = true
		frame.InputSink = true
		frame.ClipsDescendants = true
		UI.stroke(frame, colors.borderStrong, 1, 0)
		UI.backdrop(frame)

		local keypoints = normalize(initialValue, isColor)
		local selected = 1
		local closed = false
		local connections = {}
		local colorPopup
		local refreshFields
		local redraw
		local notifyChanged
		local beginDrag
		local openColorPicker
		local drag
		local frozenRange

		local function addConnection(connection)
			table.insert(connections, connection)
			return connection
		end

		local function closeColorPicker()
			if not colorPopup then
				return
			end
			local root = colorPopup.root
			colorPopup = nil
			if UI.isAlive(root) then
				UI.forgetButtons(root)
				root:Destroy()
			end
		end

		local function close()
			if closed then
				return
			end
			closed = true
			closeColorPicker()
			if options.onClose then
				options.onClose()
			end
		end

		local header = UI.create("Frame", {
			Name = "Header",
			Position = UDim2.fromOffset(0, 0),
			Size = UDim2.new(1, 0, 0, 24),
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			ZIndex = childZIndex,
		}, frame)

		local title = UI.label(
			header,
			options.title or (isColor and "ColorSequence" or "NumberSequence"),
			UDim2.fromOffset(9, 0),
			UDim2.new(1, -36, 1, 0),
			tokens.type.small,
			colors.text
		)
		title.TextXAlignment = Enum.TextXAlignment.Left
		title.TextTruncate = Enum.TextTruncate.AtEnd

		local dragHit = UI.create("TextButton", {
			Name = "Drag",
			Text = "",
			Position = UDim2.fromOffset(0, 0),
			Size = UDim2.new(1, -32, 0, 24),
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			AutoButtonColor = false,
			Active = true,
			InputSink = true,
			ZIndex = childZIndex,
		}, header)
		UI.tooltip(dragHit, "Drag to move", { placement = "below" })

		local closeButton = UI.iconButton(
			header,
			"builtin://global-icons/x.svg",
			UDim2.new(1, -26, 0, 3),
			UDim2.fromOffset(20, 18),
			close,
			{
				color = colors.panelRaised,
				hoverColor = colors.hover,
				pressedColor = colors.pressed,
				textSize = tokens.type.caption,
				radius = tokens.radius.xs,
				border = false,
				iconSize = 12,
			}
		)
		closeButton.ZIndex = childZIndex
		UI.tooltip(closeButton, "Close", { placement = "below", zIndex = baseZIndex + 4 })

		local graphTop = 28
		local graphHeight = isColor and 82 or 148
		local graph = UI.frame(
			frame,
			UDim2.fromOffset(8, graphTop),
			UDim2.new(1, -16, 0, graphHeight),
			colors.panel,
			tokens.radius.sm
		)
		graph.Name = "Graph"
		graph.ClipsDescendants = false
		graph.ZIndex = childZIndex
		UI.stroke(graph, colors.border, 1, 0)

		local plotPosition
		local plotSize
		if isColor then
			plotPosition = UDim2.fromOffset(8, 8)
			plotSize = UDim2.new(1, -16, 1, -26)
		else
			plotPosition = UDim2.fromOffset(34, 6)
			plotSize = UDim2.new(1, -42, 1, -22)
		end

		local plot = UI.create("TextButton", {
			Name = "Plot",
			Text = "",
			Position = plotPosition,
			Size = plotSize,
			BackgroundColor3 = colors.input,
			BorderSizePixel = 0,
			AutoButtonColor = false,
			Active = true,
			InputSink = true,
			ClipsDescendants = true,
			ZIndex = childZIndex,
		}, graph)
		UI.corner(plot, tokens.radius.xs)
		UI.stroke(plot, colors.border, 1, 0)

		local function newLayer(name, host, layerPosition, layerSize, clips)
			local layer = UI.create("Frame", {
				Name = name,
				Position = layerPosition or UDim2.fromOffset(0, 0),
				Size = layerSize or UDim2.fromScale(1, 1),
				BackgroundTransparency = 1,
				BorderSizePixel = 0,
				ClipsDescendants = clips ~= false,
				ZIndex = childZIndex,
			}, host or plot)
			return layer
		end

		local gridLayer = newLayer("Grid")
		local bandLayer = newLayer("Band")
		local curveLayer = newLayer("Curve")
		local tickLayer = newLayer("Ticks", graph, UDim2.fromOffset(0, 0), UDim2.fromScale(1, 1), false)
		local markerLayer = newLayer("Keypoints", graph, plotPosition, plotSize, false)

		local timeField
		local valueField
		local envelopeField
		local colorSwatch
		local colorSwatchRecord
		local colorHex

		local fieldTop = graphTop + graphHeight + 8
		local fieldHeight = 20

		UI.label(
			frame,
			"Time",
			UDim2.fromOffset(8, fieldTop),
			UDim2.fromOffset(30, fieldHeight),
			tokens.type.caption,
			colors.subtext
		)
		timeField = UI.input(frame, "", UDim2.fromOffset(40, fieldTop - 1), UDim2.fromOffset(54, fieldHeight), {
			text = "",
			textSize = tokens.type.caption,
			focusColor = tokens.color.accent,
			caretColor = tokens.color.accent,
			selectionColor = tokens.color.selection,
			radius = tokens.radius.xs,
		})
		timeField.ZIndex = childZIndex

		if isColor then
			UI.label(
				frame,
				"Color",
				UDim2.fromOffset(104, fieldTop),
				UDim2.fromOffset(34, fieldHeight),
				tokens.type.caption,
				colors.subtext
			)
			colorSwatch, _, colorSwatchRecord = UI.button(
				frame,
				"",
				UDim2.fromOffset(140, fieldTop - 1),
				UDim2.fromOffset(52, fieldHeight),
				function()
					local keypoint = keypoints[selected]
					if not keypoint then
						return
					end
					openColorPicker(colorSwatch, keypoint.Color, function(color)
						keypoint.Color = color
						refreshFields()
						redraw()
						notifyChanged()
					end)
				end,
				{
					color = colors.input,
					hoverColor = colors.input,
					pressedColor = colors.input,
					radius = tokens.radius.xs,
					border = false,
				}
			)
			colorSwatch.Name = "ColorSwatch"
			colorSwatch.ZIndex = childZIndex
			UI.stroke(colorSwatch, colors.borderStrong, 1, 0)
			UI.tooltip(colorSwatch, "Pick keypoint color", { placement = "below" })
			colorHex = UI.label(
				frame,
				"",
				UDim2.fromOffset(198, fieldTop),
				UDim2.new(1, -206, 0, fieldHeight),
				tokens.type.caption,
				colors.text
			)
		else
			UI.label(
				frame,
				"Value",
				UDim2.fromOffset(104, fieldTop),
				UDim2.fromOffset(34, fieldHeight),
				tokens.type.caption,
				colors.subtext
			)
			valueField = UI.input(frame, "", UDim2.fromOffset(140, fieldTop - 1), UDim2.fromOffset(56, fieldHeight), {
				text = "",
				textSize = tokens.type.caption,
				focusColor = tokens.color.accent,
				caretColor = tokens.color.accent,
				selectionColor = tokens.color.selection,
				radius = tokens.radius.xs,
			})
			valueField.ZIndex = childZIndex
			UI.label(
				frame,
				"Envelope",
				UDim2.fromOffset(204, fieldTop),
				UDim2.fromOffset(48, fieldHeight),
				tokens.type.caption,
				colors.subtext
			)
			envelopeField = UI.input(frame, "", UDim2.fromOffset(254, fieldTop - 1), UDim2.fromOffset(64, fieldHeight), {
				text = "",
				textSize = tokens.type.caption,
				focusColor = tokens.color.accent,
				caretColor = tokens.color.accent,
				selectionColor = tokens.color.selection,
				radius = tokens.radius.xs,
			})
			envelopeField.ZIndex = childZIndex
		end

		local buttonTop = fieldTop + 28
		local smallButtonOptions = {
			color = colors.input,
			hoverColor = colors.hover,
			pressedColor = colors.pressed,
			textSize = tokens.type.caption,
			textColor = colors.subtext,
			radius = tokens.radius.xs,
			border = false,
		}

		local deleteButton = UI.button(frame, "Delete", UDim2.fromOffset(8, buttonTop), UDim2.fromOffset(56, 20), function()
			if selected <= 1 or selected >= #keypoints then
				return
			end
			table.remove(keypoints, selected)
			selected = math.clamp(selected, 1, #keypoints)
			refreshFields()
			redraw()
			notifyChanged()
		end, smallButtonOptions)
		deleteButton.ZIndex = childZIndex
		UI.tooltip(deleteButton, "Delete the selected keypoint", { placement = "below" })

		local resetButton = UI.button(
			frame,
			"Reset",
			UDim2.new(1, -118, 0, buttonTop),
			UDim2.fromOffset(52, 20),
			function()
				drag = nil
				frozenRange = nil
				keypoints = normalize(initialValue, isColor)
				selected = math.clamp(selected, 1, #keypoints)
				refreshFields()
				redraw()
				notifyChanged()
			end,
			smallButtonOptions
		)
		resetButton.ZIndex = childZIndex
		UI.tooltip(resetButton, "Restore the sequence from when this editor opened", { placement = "below" })

		local closeFooter = UI.button(
			frame,
			"Close",
			UDim2.new(1, -60, 0, buttonTop),
			UDim2.fromOffset(52, 20),
			close,
			smallButtonOptions
		)
		closeFooter.ZIndex = childZIndex

		UI.label(
			frame,
			isColor and "Double-click the gradient to add a keypoint."
				or "Double-click the graph to add a keypoint.",
			UDim2.fromOffset(8, buttonTop + 24),
			UDim2.new(1, -16, 0, 14),
			tokens.type.caption,
			colors.muted
		)

		local function numberRange()
			local low, high = math.huge, -math.huge
			for _, keypoint in ipairs(keypoints) do
				local envelope = math.max(0, keypoint.Envelope or 0)
				low = math.min(low, keypoint.Value - envelope)
				high = math.max(high, keypoint.Value + envelope)
			end
			if low == math.huge or high - low < 0.000001 then
				local center = low == math.huge and 0 or low
				low, high = center - 0.5, center + 0.5
			end
			local pad = (high - low) * 0.1
			return low - pad, high + pad
		end

		local function currentRange()
			if frozenRange then
				return frozenRange[1], frozenRange[2]
			end
			return numberRange()
		end

		notifyChanged = function()
			if closed or not options.onChange then
				return
			end
			local ok, value = pcall(buildValue, isColor, keypoints)
			if ok then
				options.onChange(value)
			end
		end

		redraw = function()
			if closed then
				return
			end
			UI.clear(gridLayer)
			UI.clear(bandLayer)
			UI.clear(curveLayer)
			UI.clear(tickLayer)
			UI.clear(markerLayer)

			local width = plot.AbsoluteSize.X
			local height = plot.AbsoluteSize.Y
			if width < 4 or height < 4 then
				return
			end

			local plotX = plot.Position.X.Offset
			local plotY = plot.Position.Y.Offset

			if isColor then
				local barHeight = 34
				local barTop = math.floor((height - barHeight) / 2)
				for index = 1, 4 do
					local line = UI.create("Frame", {
						Position = UDim2.fromOffset(index * width / 5, 0),
						Size = UDim2.new(0, 1, 1, 0),
						BackgroundColor3 = colors.border,
						BackgroundTransparency = 0.5,
						BorderSizePixel = 0,
						ZIndex = childZIndex,
					}, gridLayer)
					line.Name = "GridLine"
				end

				local strip = UI.frame(
					bandLayer,
					UDim2.fromOffset(0, barTop),
					UDim2.new(1, 0, 0, barHeight),
					Color3.new(1, 1, 1),
					tokens.radius.xs
				)
				strip.ZIndex = childZIndex
				UI.stroke(strip, colors.border, 1, 0)
				UI.create("UIGradient", {
					Color = buildValue(true, keypoints),
					Rotation = 0,
				}, strip)

				for index = 0, 2 do
					local offset = UDim2.fromOffset(plotX + width * index / 2 - 20, plotY + height + 2)
					local label = UI.label(
						tickLayer,
						formatNumber(index / 2),
						offset,
						UDim2.fromOffset(40, 14),
						tokens.type.caption,
						colors.muted
					)
					label.TextXAlignment = Enum.TextXAlignment.Center
					label.ZIndex = childZIndex
				end

				local centerY = barTop + barHeight / 2
				for index, keypoint in ipairs(keypoints) do
					local marker = UI.create("TextButton", {
						Name = "Keypoint" .. index,
						Text = "",
						AnchorPoint = Vector2.new(0.5, 0.5),
						Position = UDim2.fromOffset(keypoint.Time * width, centerY),
						Size = UDim2.fromOffset(11, 11),
						BackgroundColor3 = keypoint.Color,
						BorderSizePixel = 0,
						AutoButtonColor = false,
						Active = true,
						Selectable = true,
						InputSink = true,
						ZIndex = childZIndex,
					}, markerLayer)
					if UI.registerFocusable then UI.registerFocusable(marker) end
					if UI.setAccessibleName then UI.setAccessibleName(marker, "Color keypoint " .. index) end
					UI.corner(marker, 2)
					local markerFocus = UI.stroke(marker, index == selected and colors.accent or colors.borderStrong, index == selected and 2 or 1, 0)
				marker.SelectionGained:Connect(function() markerFocus.Color = colors.focus; markerFocus.Thickness = 2 end)
				marker.SelectionLost:Connect(function() markerFocus.Color = index == selected and colors.accent or colors.borderStrong; markerFocus.Thickness = index == selected and 2 or 1 end)
				marker.Activated:Connect(function()
					selected = index
					refreshFields()
					redraw()
				end)
					marker.MouseButton1Down:Connect(function()
						selected = index
						refreshFields()
						redraw()
						beginDrag(index)
					end)
				end
				return
			end

			local low, high = currentRange()
			local function toY(value)
				return height - (value - low) / (high - low) * height
			end

			for index = 1, 4 do
				local vertical = UI.create("Frame", {
					Position = UDim2.fromOffset(index * width / 5, 0),
					Size = UDim2.new(0, 1, 1, 0),
					BackgroundColor3 = colors.border,
					BackgroundTransparency = 0.55,
					BorderSizePixel = 0,
					ZIndex = childZIndex,
				}, gridLayer)
				vertical.Name = "GridLine"
				local horizontal = UI.create("Frame", {
					Position = UDim2.fromOffset(0, index * height / 4),
					Size = UDim2.new(1, 0, 0, 1),
					BackgroundColor3 = colors.border,
					BackgroundTransparency = 0.55,
					BorderSizePixel = 0,
					ZIndex = childZIndex,
				}, gridLayer)
				horizontal.Name = "GridLine"
			end

			for index = 1, 4 do
				local value = low + (high - low) * (index / 4)
				local y = plotY + height - (index / 4) * height
				local label = UI.label(
					tickLayer,
					formatNumber(value),
					UDim2.fromOffset(2, y - 7),
					UDim2.fromOffset(plotX - 7, 14),
					tokens.type.caption,
					colors.muted
				)
				label.TextXAlignment = Enum.TextXAlignment.Right
				label.ZIndex = childZIndex
			end

			for index = 0, 2 do
				local label = UI.label(
					tickLayer,
					formatNumber(index / 2),
					UDim2.fromOffset(plotX + width * index / 2 - 20, plotY + height + 2),
					UDim2.fromOffset(40, 14),
					tokens.type.caption,
					colors.muted
				)
				label.TextXAlignment = Enum.TextXAlignment.Center
				label.ZIndex = childZIndex
			end

			local steps = math.clamp(math.floor(width / 2), 16, 220)
			for index = 0, steps - 1 do
				local startTime, endTime = index / steps, (index + 1) / steps
				local startValue, startEnvelope = sampleNumber(keypoints, startTime)
				local endValue, endEnvelope = sampleNumber(keypoints, endTime)
				local top = math.clamp(toY(math.max(startValue + startEnvelope, endValue + endEnvelope)), 0, height)
				local bottom = math.clamp(toY(math.min(startValue - startEnvelope, endValue - endEnvelope)), 0, height)
				if bottom - top < 0.5 then
					bottom = math.min(height, top + 1)
				end
				local column = UI.frame(
					bandLayer,
					UDim2.fromOffset(index / steps * width, top),
					UDim2.fromOffset(math.max(1, width / steps + 0.5), math.max(1, bottom - top)),
					colors.error,
					0
				)
				column.Name = "Envelope"
				column.BackgroundTransparency = 0.74
				column.ZIndex = childZIndex
			end

			local curveSteps = math.clamp(math.floor(width / 3), 12, 180)
			for index = 0, curveSteps - 1 do
				local startTime, endTime = index / curveSteps, (index + 1) / curveSteps
				local startValue = sampleNumber(keypoints, startTime)
				local endValue = sampleNumber(keypoints, endTime)
				drawLine(
					curveLayer,
					startTime * width,
					toY(startValue),
					endTime * width,
					toY(endValue),
					1.5,
					colors.text,
					0.1,
					childZIndex
				)
			end

			for index, keypoint in ipairs(keypoints) do
				local marker = UI.create("TextButton", {
					Name = "Keypoint" .. index,
					Text = "",
					AnchorPoint = Vector2.new(0.5, 0.5),
					Position = UDim2.fromOffset(keypoint.Time * width, toY(keypoint.Value)),
					Size = UDim2.fromOffset(11, 11),
					BackgroundColor3 = colors.text,
					BorderSizePixel = 0,
					AutoButtonColor = false,
					Active = true,
					Selectable = true,
					InputSink = true,
					ZIndex = childZIndex,
				}, markerLayer)
				if UI.registerFocusable then UI.registerFocusable(marker) end
				if UI.setAccessibleName then UI.setAccessibleName(marker, "Number keypoint " .. index) end
				UI.corner(marker, 6)
				local markerFocus = UI.stroke(marker, index == selected and colors.accent or colors.borderStrong, index == selected and 2 or 1, 0)
				marker.SelectionGained:Connect(function() markerFocus.Color = colors.focus; markerFocus.Thickness = 2 end)
				marker.SelectionLost:Connect(function() markerFocus.Color = index == selected and colors.accent or colors.borderStrong; markerFocus.Thickness = index == selected and 2 or 1 end)
				marker.Activated:Connect(function()
					selected = index
					refreshFields()
					redraw()
				end)
				marker.MouseButton1Down:Connect(function()
					selected = index
					refreshFields()
					redraw()
					beginDrag(index)
				end)
			end
		end

		refreshFields = function()
			if closed or not UI.isAlive(timeField) then
				return
			end
			local keypoint = keypoints[selected]
			if not keypoint then
				return
			end
			local timeLocked = selected <= 1 or selected >= #keypoints
			timeField.TextEditable = not timeLocked
			timeField.TextColor3 = timeLocked and colors.muted or colors.text
			if not timeField:IsFocused() then
				timeField.Text = formatNumber(keypoint.Time)
			end
			if isColor then
				if colorSwatch and UI.isAlive(colorSwatch) then
					local color = keypoint.Color
					colorSwatch.BackgroundColor3 = color
					if colorSwatchRecord then
						colorSwatchRecord.color = color
						colorSwatchRecord.defaultColor = color
						colorSwatchRecord.hoverColor = color
						colorSwatchRecord.defaultHoverColor = color
						colorSwatchRecord.pressedColor = color
					end
					colorHex.Text = string.format(
						"#%02X%02X%02X",
						math.floor(color.R * 255 + 0.5),
						math.floor(color.G * 255 + 0.5),
						math.floor(color.B * 255 + 0.5)
					)
				end
			else
				if valueField and not valueField:IsFocused() then
					valueField.Text = formatNumber(keypoint.Value)
				end
				if envelopeField and not envelopeField:IsFocused() then
					envelopeField.Text = formatNumber(keypoint.Envelope or 0)
				end
			end
			if deleteButton then
				local locked = selected <= 1 or selected >= #keypoints
				for _, descendant in ipairs(deleteButton:GetDescendants()) do
					if descendant:IsA("TextLabel") then
						descendant.TextColor3 = locked and colors.muted or colors.subtext
					end
				end
			end
		end

		beginDrag = function(index)
			if not keypoints[index] then
				return
			end
			drag = { index = index }
			if not isColor then
				drag.range = { numberRange() }
				frozenRange = drag.range
			end
		end

		openColorPicker = function(anchor, initialColor, callback)
			closeColorPicker()
			local host = frame.Parent or frame
			local pickerWidth, pickerHeight = 252, 458
			local bounds = workspace:GetWindowDimensions()
			local absoluteX = tonumber(frame.AbsolutePosition.X) or 0
			local absoluteY = tonumber(frame.AbsolutePosition.Y) or 0
			if anchor then
				absoluteX = tonumber(anchor.AbsolutePosition.X) or absoluteX
				absoluteY = tonumber(anchor.AbsolutePosition.Y) or absoluteY
			end
			local x = absoluteX + 60
			if x + pickerWidth > bounds.X - 4 then
				x = absoluteX - pickerWidth - 10
			end
			x = math.clamp(x, 4, math.max(4, bounds.X - pickerWidth - 4))
			local y = math.clamp(absoluteY - 28, 4, math.max(4, bounds.Y - pickerHeight - 4))
			local hostOrigin = host.AbsolutePosition
			local root = UI.create("Frame", {
				Name = "SequenceColorPopup",
				Position = UDim2.fromOffset(0, 0),
				Size = UDim2.fromScale(1, 1),
				BackgroundTransparency = 1,
				BorderSizePixel = 0,
				ZIndex = baseZIndex + 30,
			}, host)
			local dismiss = UI.create("TextButton", {
				Name = "Dismiss",
				Text = "",
				Position = UDim2.fromOffset(0, 0),
				Size = UDim2.fromScale(1, 1),
				BackgroundTransparency = 1,
				BorderSizePixel = 0,
				AutoButtonColor = false,
				Active = true,
				InputSink = true,
				ZIndex = baseZIndex + 30,
			}, root)
			local closePicker
			local pickerFrame, pickerController = UI.colorPicker(
				root,
				UDim2.fromOffset(x - hostOrigin.X, y - hostOrigin.Y),
				UDim2.fromOffset(pickerWidth, pickerHeight),
				initialColor,
				callback,
				{
					onConfirm = function()
						if closePicker then
							closePicker()
						end
					end,
					onCancel = function()
						if closePicker then
							closePicker()
						end
					end,
				}
			)
			pickerFrame.Visible = true
			pickerFrame.Active = true
			pickerFrame.InputSink = true
			setZIndex(pickerFrame, baseZIndex + 31)
			closePicker = function()
				if colorPopup and colorPopup.root == root then
					closeColorPicker()
				end
			end
			dismiss.Activated:Connect(closePicker)
			local pickerClose = UI.iconButton(
				pickerFrame,
				"builtin://global-icons/x.svg",
				UDim2.new(1, -24, 0, 3),
				UDim2.fromOffset(18, 18),
				closePicker,
				{
					color = colors.panelRaised,
					hoverColor = colors.hover,
					pressedColor = colors.pressed,
					radius = tokens.radius.xs,
					border = false,
					iconSize = 12,
				}
			)
			setZIndex(pickerClose, baseZIndex + 33)
			UI.tooltip(pickerClose, "Close color picker", { placement = "below", zIndex = baseZIndex + 34 })
			colorPopup = { root = root, controller = pickerController }
		end

		addConnection(UserInputService.InputChanged:Connect(function(input)
			if closed or not drag or input.UserInputType ~= Enum.UserInputType.MouseMovement then
				return
			end
			local keypoint = keypoints[drag.index]
			if not keypoint then
				drag = nil
				return
			end
			local width, height = plot.AbsoluteSize.X, plot.AbsoluteSize.Y
			if width <= 0 or height <= 0 then
				return
			end
			local origin = plot.AbsolutePosition
			local mouse = UserInputService:GetMouseLocation()
			local locked = drag.index <= 1 or drag.index >= #keypoints
			if not locked then
				keypoint.Time = clamp01((mouse.X - origin.X) / width)
			end
			if not isColor then
				local low, high = drag.range[1], drag.range[2]
				keypoint.Value = low + (1 - clamp01((mouse.Y - origin.Y) / height)) * (high - low)
			end
			if not locked then
				local newIndex = sortKeypoints(keypoints, keypoint)
				if newIndex then
					drag.index = newIndex
					selected = newIndex
				end
			else
				selected = drag.index
			end
			notifyChanged()
			refreshFields()
			redraw()
		end))

		addConnection(UserInputService.InputEnded:Connect(function(input)
			if input.UserInputType ~= Enum.UserInputType.MouseButton1 or not drag then
				return
			end
			drag = nil
			frozenRange = nil
			redraw()
		end))

		local lastClick

		plot.MouseButton1Down:Connect(function(x, y)
			local now = os.clock()
			local point = Vector2.new(x, y)
			if lastClick and now - lastClick.time <= 0.35 and (point - lastClick.position).Magnitude <= 6 then
				lastClick = nil
				local width = plot.AbsoluteSize.X
				if width <= 0 then
					return
				end
				local time = clamp01((x - plot.AbsolutePosition.X) / width)
				if time <= 0.001 or time >= 0.999 then
					return
				end
				for _, keypoint in ipairs(keypoints) do
					if math.abs(keypoint.Time - time) < 0.01 then
						return
					end
				end
				local keypoint
				if isColor then
					keypoint = makeKeypoint(time, 0, 0, sampleColor(keypoints, time))
				else
					local value = sampleNumber(keypoints, time)
					keypoint = makeKeypoint(time, value, 0)
				end
				table.insert(keypoints, keypoint)
				selected = sortKeypoints(keypoints, keypoint) or 1
				refreshFields()
				redraw()
				notifyChanged()
			else
				lastClick = { time = now, position = point }
			end
		end)

		timeField.FocusLost:Connect(function()
			if closed then
				return
			end
			local keypoint = keypoints[selected]
			local value = tonumber(timeField.Text)
			if keypoint and isFiniteNumber(value) and selected > 1 and selected < #keypoints then
				keypoint.Time = clamp01(value)
				selected = sortKeypoints(keypoints, keypoint) or selected
				notifyChanged()
				redraw()
			end
			refreshFields()
		end)

		if not isColor then
			valueField.FocusLost:Connect(function()
				if closed then
					return
				end
				local keypoint = keypoints[selected]
				local value = tonumber(valueField.Text)
				if keypoint and isFiniteNumber(value) then
					keypoint.Value = value
					notifyChanged()
					redraw()
				end
				refreshFields()
			end)
			envelopeField.FocusLost:Connect(function()
				if closed then
					return
				end
				local keypoint = keypoints[selected]
				local value = tonumber(envelopeField.Text)
				if keypoint and isFiniteNumber(value) then
					keypoint.Envelope = math.max(0, value)
					notifyChanged()
					redraw()
				end
				refreshFields()
			end)
		end

		local dragStart
		local dragOrigin
		dragHit.MouseButton1Down:Connect(function()
			if dragStart then
				return
			end
			dragStart = UserInputService:GetMouseLocation()
			dragOrigin = frame.Position
		end)
		addConnection(UserInputService.InputChanged:Connect(function(input)
			if not dragStart or input.UserInputType ~= Enum.UserInputType.MouseMovement then
				return
			end
			local delta = UserInputService:GetMouseLocation() - dragStart
			frame.Position = UDim2.fromOffset(dragOrigin.X.Offset + delta.X, dragOrigin.Y.Offset + delta.Y)
		end))
		addConnection(UserInputService.InputEnded:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 then
				dragStart = nil
			end
		end))

		addConnection(plot:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
			redraw()
		end))

		setZIndex(frame, childZIndex)
		frame.ZIndex = baseZIndex

		refreshFields()
		redraw()

		local controller = { frame = frame }

		function controller:GetValue()
			return buildValue(isColor, keypoints)
		end

		function controller:SetValue(value, silent)
			keypoints = normalize(value, isColor)
			selected = math.clamp(selected, 1, #keypoints)
			refreshFields()
			redraw()
			if not silent then
				notifyChanged()
			end
		end

		function controller:Close()
			close()
		end

		function controller:Destroy()
			closed = true
			closeColorPicker()
			for _, connection in ipairs(connections) do
				connection:Disconnect()
			end
			connections = {}
			UI.forgetButtons(frame)
			if UI.isAlive(frame) then
				frame:Destroy()
			end
		end

		frame.Destroying:Connect(function()
			closed = true
			closeColorPicker()
			for _, connection in ipairs(connections) do
				connection:Disconnect()
			end
			connections = {}
		end)

		return frame, controller
	end
end
