return function(ctx)
	local UI = ctx.UI
	local shared = ctx.shared
	local UserInputService = game:GetService("UserInputService")

	function UI.popover(anchor, options)
		options = options or {}

		local colors = UI.tokens.color
		local popoverSize = options.size or UDim2.fromOffset(260, 140)
		local offset = options.offset or UI.tokens.space.sm
		local placement = options.placement or "below"
		local animate = options.animate == true
		local openDuration = options.openDuration or 0.28
		local closeDuration = options.closeDuration or 0.18
		local slideDistance = options.slideDistance or 10
		local dimBase = options.backdropTransparency or 0.6

		local backdrop = nil
		if options.backdrop ~= false then
			backdrop = UI.create("TextButton", {
				Name = "PopoverBackdrop",
				Position = UDim2.fromOffset(0, 0),
				Size = UDim2.fromScale(1, 1),
				BackgroundColor3 = colors.scrim or colors.canvas,
				BackgroundTransparency = 1,
				BorderSizePixel = 0,
				Text = "",
				AutoButtonColor = false,
				ZIndex = 1,
				Visible = false,
			}, UI.contextMenuOverlay())
		end

		local frame = UI.frame(
			UI.contextMenuOverlay(),
			UDim2.fromOffset(0, 0),
			popoverSize,
			options.color or colors.popover or colors.panelRaised,
			options.radius or UI.tokens.radius.md,
			options.radius == nil and "md" or nil
		)
		frame.Name = "Popover"
		frame.ZIndex = 10
		frame.Visible = false
		UI.stroke(frame, options.borderColor or colors.border, 1, options.borderTransparency or 0)

		local controller = { frame = frame, backdrop = backdrop, open = false }
		local content = UI.create("Frame", {
			Name = "Content",
			Position = UDim2.fromOffset(0, 0),
			Size = UDim2.fromScale(1, 1),
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
		}, frame)

		local alpha = 0
		local target = 0
		local openStart = nil
		local openFromAlpha = 0
		local closeStart = nil
		local closeFromAlpha = 0
		local placedPosition = nil
		local slideOffset = Vector2.new(0, -slideDistance)
		local closeNotified = true
		local fades = {}

		local function captureFades()
			fades = {}

			local function add(obj)
				if obj:IsA("GuiObject") then
					table.insert(fades, { obj = obj, prop = "BackgroundTransparency", base = obj.BackgroundTransparency })
				end
				if obj:IsA("TextLabel") or obj:IsA("TextButton") or obj:IsA("TextBox") then
					table.insert(fades, { obj = obj, prop = "TextTransparency", base = obj.TextTransparency })
				end
				if obj:IsA("ImageLabel") or obj:IsA("ImageButton") then
					table.insert(fades, { obj = obj, prop = "ImageTransparency", base = obj.ImageTransparency })
				end
				if obj:IsA("ScrollingFrame") then
					table.insert(fades, {
						obj = obj,
						prop = "ScrollBarImageTransparency",
						base = obj.ScrollBarImageTransparency,
					})
				end
				if obj:IsA("UIStroke") then
					table.insert(fades, { obj = obj, prop = "Transparency", base = obj.Transparency })
				end
			end

			add(frame)
			for _, descendant in ipairs(frame:GetDescendants()) do
				add(descendant)
			end
		end

		local function applyAlpha(value)
			local eased = value * value * (3 - 2 * value)

			for _, fade in ipairs(fades) do
				if UI.isAlive(fade.obj) then
					pcall(function()
						fade.obj[fade.prop] = 1 - (1 - fade.base) * eased
					end)
				end
			end

			if backdrop and UI.isAlive(backdrop) then
				backdrop.BackgroundTransparency = 1 - (1 - dimBase) * eased
			end

			if placedPosition then
				frame.Position = UDim2.fromOffset(
					placedPosition.X + slideOffset.X * (1 - eased),
					placedPosition.Y + slideOffset.Y * (1 - eased)
				)
			end
		end

		local animTask
		local function finishHidden()
			frame.Visible = false
			if backdrop then
				backdrop.Visible = false
			end
			if not closeNotified then
				closeNotified = true
				if options.onClose then
					options.onClose()
				end
			end
		end

		animTask = ctx.animations.newTask(function()
			if not UI.isAlive(frame) then
				return false
			end

			local reduced = shared.reduceMotion == true
			local now = os.clock()
			local finished

			if target <= 0 then
				local t = 1
				if closeDuration > 0 and not reduced and closeStart then
					t = math.clamp((now - closeStart) / closeDuration, 0, 1)
				end
				alpha = closeFromAlpha * (1 - t)
				finished = t >= 1
			else
				local t = 1
				if openDuration > 0 and not reduced and openStart then
					t = math.clamp((now - openStart) / openDuration, 0, 1)
				end
				alpha = openFromAlpha + (1 - openFromAlpha) * t
				finished = t >= 1
			end

			if finished then
				alpha = target
			end

			applyAlpha(alpha)

			if finished and target <= 0 then
				finishHidden()
			end

			return not finished
		end)

		local function wake()
			if UI.isAlive(frame) then
				animTask:Wake()
			end
		end

		local function place()
			if not anchor or not UI.isAlive(anchor) then
				return
			end
			local anchorPosition = anchor.AbsolutePosition
			local anchorSize = anchor.AbsoluteSize
			local width = popoverSize.X.Offset
			local height = popoverSize.Y.Offset
			local x = anchorPosition.X
			local y = anchorPosition.Y + anchorSize.Y + offset

			if placement == "above" then
				y = anchorPosition.Y - height - offset
				slideOffset = Vector2.new(0, slideDistance)
			elseif placement == "right" then
				x = anchorPosition.X + anchorSize.X + offset
				y = anchorPosition.Y
				slideOffset = Vector2.new(-slideDistance, 0)
			elseif placement == "left" then
				x = anchorPosition.X - width - offset
				y = anchorPosition.Y
				slideOffset = Vector2.new(slideDistance, 0)
			else
				slideOffset = Vector2.new(0, -slideDistance)
			end

			local viewport = workspace.CurrentCamera and workspace.CurrentCamera.ViewportSize or Vector2.new(1920, 1080)
			x = math.clamp(x, UI.tokens.space.sm, math.max(UI.tokens.space.sm, viewport.X - width - UI.tokens.space.sm))
			y = math.clamp(y, UI.tokens.space.sm, math.max(UI.tokens.space.sm, viewport.Y - height - UI.tokens.space.sm))

			placedPosition = Vector2.new(x, y)
			applyAlpha(alpha)
		end

		function controller.Close()
			if not controller.open then
				return
			end
			controller.open = false
			target = 0
			closeStart = os.clock()
			closeFromAlpha = alpha
			if shared.openPopover == controller then
				shared.openPopover = nil
			end
			if animate then
				wake()
			else
				alpha = 0
				applyAlpha(0)
				finishHidden()
			end
		end

		function controller.Open()
			if controller.open and target > 0 then
				return
			end
			if shared.openPopover and shared.openPopover ~= controller then
				shared.openPopover.Close()
			end
			controller.open = true
			closeNotified = false
			target = 1
			openStart = os.clock()
			openFromAlpha = alpha
			shared.openPopover = controller
			place()
			frame.Visible = true
			if backdrop then
				backdrop.Visible = true
			end
			if animate then
				applyAlpha(alpha)
				wake()
			else
				alpha = 1
				applyAlpha(1)
			end
			if options.onOpen then
				options.onOpen()
			end
		end

		function controller.Toggle()
			if controller.open then
				controller.Close()
			else
				controller.Open()
			end
		end

		function controller.IsOpen()
			return controller.open
		end

		function controller.Destroy()
			controller.open = false
			target = 0
			if shared.openPopover == controller then
				shared.openPopover = nil
			end
			animTask:Destroy()
			if backdrop and UI.isAlive(backdrop) then
				backdrop:Destroy()
			end
			if UI.isAlive(frame) then
				frame:Destroy()
			end
		end

		if backdrop then
			backdrop.Activated:Connect(function()
				controller.Close()
			end)
		end

		if anchor then
			anchor.Destroying:Connect(function()
				controller.Destroy()
			end)
		end

		local inputConnection = UserInputService.InputBegan:Connect(function(input, gameProcessed)
			if controller.open and not gameProcessed and input.KeyCode == Enum.KeyCode.Escape then
				controller.Close()
			end
		end)

		frame.Destroying:Connect(function()
			inputConnection:Disconnect()
			animTask:Destroy()
			if shared.openPopover == controller then
				shared.openPopover = nil
			end
		end)

		if options.build then
			options.build(content, controller)
		end

		captureFades()

		return controller
	end
end
