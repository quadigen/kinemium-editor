return function(ctx)
	local UI = ctx.UI
	local shared = ctx.shared
	local colors = UI.tokens.color
	local tooltipSmoothTowards = ctx.tooltipSmoothTowards

	function UI.tooltipRoot()
		if shared.tooltipRoot and UI.isAlive(shared.tooltipRoot) then
			return shared.tooltipRoot
		end

		local root = UI.create(
			"ScreenGui",
			{ Name = "Tooltips", DisplayOrder = 4700, IgnoreGuiInset = true, RenderOnTop = true, Enabled = true },
			game.CoreGui
		)

		shared.tooltipRoot = root

		return root
	end

	function UI.tooltip(target, text, options)
		options = options or {}

		if UI.setAccessibleName then
			UI.setAccessibleName(target, text)
		end

		local colors = UI.tokens.color

		shared.tooltips = shared.tooltips or {}

		local existing = shared.tooltips[target]
		if existing then
			existing:SetText(text)
			return existing
		end

		local hoverDelay = options.hoverDelay or 0.4

		local fadeSpeed = options.fadeSpeed or 14

		local riseDistance = options.riseDistance or 6

		local padding = options.padding or 6

		local gap = options.gap or 8

		local screenMargin = options.screenMargin or 4

		local placement = options.placement or "cursor"

		local offset = options.offset or Vector2.new(12, 20)

		local textSize = options.textSize or UI.tokens.type.caption

		local maxWidth = options.maxWidth

		local backgroundTransparency = options.backgroundTransparency or UI.tokens.backdrop.surfaceTransparency

		local borderTransparency = options.borderTransparency or 0

		local textTransparency = options.textTransparency or 0

		local root = UI.tooltipRoot()

		local tooltip = UI.create("Frame", {

			Name = "Tooltip",

			Position = UDim2.fromOffset(0, 0),

			Size = UDim2.fromOffset(1, 1),

			BackgroundColor3 = options.backgroundColor or colors.popover or colors.surface,

			BackgroundTransparency = 1,

			BorderSizePixel = 0,

			Active = false,

			InputSink = false,

			Selectable = false,

			Visible = false,

			ZIndex = options.zIndex or 100000,
		}, root)

		if options.backdrop == true then
			UI.backdrop(tooltip)
		end
		UI.corner(tooltip, options.cornerRadius or UI.tokens.radius.sm, options.cornerRadius == nil and "sm" or nil)

		local stroke = UI.stroke(tooltip, options.borderColor or colors.borderStrong, options.borderThickness or 1, 1)

		local label = UI.create("TextLabel", {

			Name = "Text",

			Text = tostring(text or ""),

			Position = UDim2.fromOffset(padding, padding),

			Size = UDim2.fromOffset(1, 1),

			BackgroundTransparency = 1,

			BorderSizePixel = 0,

			TextSize = textSize,

			TextColor3 = options.textColor or colors.text,

			TextTransparency = 1,

			TextWrapped = maxWidth ~= nil,

			ZIndex = (options.zIndex or 100000) + 1,
		}, tooltip)

		local state = {

			hovered = false,

			hoverTime = 0,

			alpha = 0,

			anchorMouse = Vector2.new(0, 0),

			mouse = Vector2.new(0, 0),

			destroyed = false,
		}

		local controller = {}

		local lastWidth, lastHeight
		local lastLabelWidth, lastLabelHeight
		local lastX, lastY, lastAlpha

		local function updateSize()
			local bounds = label.TextBounds

			if not bounds then
				return tooltip.AbsoluteSize.X, tooltip.AbsoluteSize.Y
			end

			local contentWidth = math.max(bounds.X, 1)

			local contentHeight = math.max(bounds.Y, textSize)

			if maxWidth then
				contentWidth = math.min(contentWidth, maxWidth)

				contentWidth = maxWidth
			end

			if contentWidth ~= lastLabelWidth or contentHeight ~= lastLabelHeight then
				label.Size = UDim2.fromOffset(contentWidth, contentHeight)
				lastLabelWidth, lastLabelHeight = contentWidth, contentHeight
			end

			local width = contentWidth + padding * 2
			local height = contentHeight + padding * 2
			if width ~= lastWidth or height ~= lastHeight then
				tooltip.Size = UDim2.fromOffset(width, height)
				lastWidth, lastHeight = width, height
			end

			return width, height
		end

		local function calculatePosition(width, height)
			local targetPosition = target.AbsolutePosition

			local targetSize = target.AbsoluteSize

			local x
			local y

			if placement == "cursor" then
				local anchor = options.followCursor and state.mouse or state.anchorMouse

				x = anchor.X + offset.X

				y = anchor.Y + offset.Y
			elseif placement == "above" then
				x = targetPosition.X + (targetSize.X - width) / 2

				y = targetPosition.Y - height - gap
			elseif placement == "below" then
				x = targetPosition.X + (targetSize.X - width) / 2

				y = targetPosition.Y + targetSize.Y + gap
			elseif placement == "left" then
				x = targetPosition.X - width - gap

				y = targetPosition.Y + (targetSize.Y - height) / 2
			else
				x = targetPosition.X + targetSize.X + gap

				y = targetPosition.Y + (targetSize.Y - height) / 2
			end

			local rise = (1 - state.alpha) * riseDistance

			if placement == "left" then
				x -= rise
			elseif placement == "right" then
				x += rise
			else
				y -= rise
			end

			local screenSize = root.AbsoluteSize

			if screenSize then
				x = math.clamp(x, screenMargin, math.max(screenMargin, screenSize.X - width - screenMargin))

				y = math.clamp(y, screenMargin, math.max(screenMargin, screenSize.Y - height - screenMargin))
			end

			return x, y
		end

		local function updateTransparency()
			tooltip.BackgroundTransparency = 1 - state.alpha * (1 - backgroundTransparency)

			stroke.Transparency = 1 - state.alpha * (1 - borderTransparency)

			label.TextTransparency = 1 - state.alpha * (1 - textTransparency)
		end

		local animation
		local visibilityConnections = {}
		local function clearVisibilityConnections()
			for _, connection in ipairs(visibilityConnections) do
				connection:Disconnect()
			end
			table.clear(visibilityConnections)
		end
		local destroyConnection
		local overlayDestroyConnection
		local function wake()
			if not state.destroyed then animation:Wake() end
		end
		local function watchVisibility()
			clearVisibilityConnections()
			local current = target
			while current do
				if current:IsA("GuiObject") then
					table.insert(visibilityConnections, current:GetPropertyChangedSignal("Visible"):Connect(wake))
				elseif current:IsA("ScreenGui") then
					table.insert(visibilityConnections, current:GetPropertyChangedSignal("Enabled"):Connect(wake))
				end
				table.insert(visibilityConnections, current.AncestryChanged:Connect(function()
					clearVisibilityConnections()
					wake()
				end))
				current = current.Parent
			end
			table.insert(visibilityConnections, target:GetPropertyChangedSignal("AbsolutePosition"):Connect(wake))
			table.insert(visibilityConnections, target:GetPropertyChangedSignal("AbsoluteSize"):Connect(wake))
			table.insert(visibilityConnections, root:GetPropertyChangedSignal("AbsoluteSize"):Connect(wake))
			table.insert(visibilityConnections, label:GetPropertyChangedSignal("TextBounds"):Connect(wake))
		end
		local enterConnection = target.MouseEnter:Connect(function(x, y)
			state.hovered = true

			state.hoverTime = 0

			state.anchorMouse = Vector2.new(x, y)

			state.mouse = state.anchorMouse
			wake()
		end)

		local leaveConnection = target.MouseLeave:Connect(function()
			state.hovered = false

			state.hoverTime = 0
			wake()
		end)

		local focusConnection = target.SelectionGained:Connect(function()
			state.hovered = true

			state.hoverTime = 0
			state.anchorMouse = Vector2.new(target.AbsolutePosition.X, target.AbsolutePosition.Y + target.AbsoluteSize.Y)
			state.mouse = state.anchorMouse
			wake()
		end)

		local focusLostConnection = target.SelectionLost:Connect(function()
			state.hovered = false

			state.hoverTime = 0
			wake()
		end)

		local moveConnection
		if options.followCursor then
			moveConnection = target.MouseMoved:Connect(function(x, y)
				state.mouse = Vector2.new(x, y)
				if state.hovered then wake() end
			end)
		end

		animation = ctx.animations.newTask(function(dt)
			if state.destroyed then
				return
			end

			if not UI.isAlive(target) or not UI.isAlive(tooltip) then
				controller:Destroy()
				return false
			end
			if not ctx.isVisible(target) then
				state.hovered = false
				state.hoverTime = 0
				state.alpha = 0
				clearVisibilityConnections()
				tooltip.Visible = false
				return false
			end

			if state.hovered then
				state.hoverTime = math.min(hoverDelay, state.hoverTime + dt)
			else
				state.hoverTime = 0
			end

			local targetAlpha = state.hovered and state.hoverTime >= hoverDelay and 1 or 0

			state.alpha = tooltipSmoothTowards(state.alpha, targetAlpha, fadeSpeed, dt)

			if math.abs(state.alpha - targetAlpha) < 0.01 then
				state.alpha = targetAlpha
			end

			if state.alpha <= 0.001 then
				if tooltip.Visible then tooltip.Visible = false end
				if not state.hovered then clearVisibilityConnections() end
				return state.hovered
			end

			if not tooltip.Visible then tooltip.Visible = true end

			local width, height = updateSize()
			local x, y = calculatePosition(width, height)
			if x ~= lastX or y ~= lastY then
				tooltip.Position = UDim2.fromOffset(x, y)
				lastX, lastY = x, y
			end
			if state.alpha ~= lastAlpha then
				updateTransparency()
				lastAlpha = state.alpha
			end
			if state.hovered and state.alpha == 1 then
				if #visibilityConnections == 0 then watchVisibility() end
				return false
			end
			return true
		end)

		function controller:SetText(newText)
			local value = tostring(newText or "")
			if UI.setAccessibleName then
				UI.setAccessibleName(target, value)
			end
			if label.Text ~= value then
				label.Text = value
				if state.hovered or state.alpha > 0 then wake() end
			end
		end

		function controller:SetPlacement(newPlacement)
			placement = newPlacement or "cursor"
			if state.hovered or state.alpha > 0 then wake() end
		end

		function controller:Show()
			state.hovered = true

			state.hoverTime = hoverDelay
			wake()
		end

		function controller:Hide()
			state.hovered = false

			state.hoverTime = 0
			wake()
		end

		function controller:Destroy()
			if state.destroyed then
				return
			end

			state.destroyed = true

			if shared.tooltips and shared.tooltips[target] == controller then
				shared.tooltips[target] = nil
			end

			enterConnection:Disconnect()

			leaveConnection:Disconnect()

			if focusConnection then focusConnection:Disconnect() end

			if focusLostConnection then focusLostConnection:Disconnect() end

			if moveConnection then moveConnection:Disconnect() end

			animation:Destroy()
			clearVisibilityConnections()
			if destroyConnection then
				destroyConnection:Disconnect()
				destroyConnection = nil
			end

			if overlayDestroyConnection then
				overlayDestroyConnection:Disconnect()
				overlayDestroyConnection = nil
			end
			if UI.isAlive(tooltip) then tooltip:Destroy() end
		end

		controller.frame = tooltip
		controller.label = label
		controller.target = target

		destroyConnection = target.Destroying:Connect(function()
			controller:Destroy()
		end)
		overlayDestroyConnection = tooltip.Destroying:Connect(function()
			controller:Destroy()
		end)
		shared.tooltips[target] = controller

		return controller
	end
end
