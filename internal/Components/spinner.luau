return function(ctx)
	local UI = ctx.UI
	local shared = ctx.shared

	function UI.spinner(parent, position, size, options)
		options = options or {}

		local colors = UI.tokens.color
		local outer = UI.create("Frame", {
			Name = "Spinner",
			Position = position or UDim2.fromOffset(0, 0),
			Size = size or UDim2.fromOffset(16, 16),
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
		}, parent)

		local width = size and size.X.Offset or 16
		local height = size and size.Y.Offset or 16
		local diameter = math.min(width, height)
		local dotSize = math.max(2, math.floor(diameter * 0.18))
		local radius = math.max(0, diameter / 2 - dotSize / 2)

		local rotor = UI.create("Frame", {
			Name = "Rotor",
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 0.5),
			Size = UDim2.fromScale(1, 1),
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
		}, outer)

		local dotColor = options.color or colors.subtext
		local dotCount = options.dots or 8

		for index = 1, dotCount do
			local angle = (index - 1) / dotCount * math.pi * 2
			local dot = UI.create("Frame", {
				Name = "Dot" .. index,
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromOffset(
					width / 2 + math.cos(angle) * radius,
					height / 2 + math.sin(angle) * radius
				),
				Size = UDim2.fromOffset(dotSize, dotSize),
				BackgroundColor3 = dotColor,
				BackgroundTransparency = options.transparency or (index - 1) / dotCount * 0.7,
				BorderSizePixel = 0,
			}, rotor)
			UI.corner(dot, math.floor(dotSize / 2))
		end

		if shared.reduceMotion then
			return outer
		end

		local angle = 0
		local task = ctx.animations.newTask(function(dt)
			if not UI.isAlive(outer) then
				return false
			end
			angle = (angle + dt * 540) % 360
			rotor.Rotation = angle
			return true
		end)
		task:Wake()
		outer.Destroying:Connect(function()
			task:Destroy()
		end)

		return outer
	end
end
