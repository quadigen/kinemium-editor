return function(ctx)
	local UI = ctx.UI
	local shared = ctx.shared

	function UI.skeleton(parent, position, size, options)
		options = options or {}

		local colors = UI.tokens.color
		local frame = UI.frame(
			parent,
			position or UDim2.fromOffset(0, 0),
			size or UDim2.fromOffset(120, 16),
			options.color or colors.mutedSurface or colors.surfaceAlt,
			options.radius or UI.tokens.radius.sm,
			options.radius == nil and "sm" or nil
		)
		frame.Name = "Skeleton"
		frame.BackgroundTransparency = options.transparency or 0.45

		if shared.reduceMotion then
			return frame
		end

		local elapsed = 0
		local task = ctx.animations.newTask(function(dt)
			if not UI.isAlive(frame) then
				return false
			end
			elapsed += dt
			frame.BackgroundTransparency = 0.55 + math.sin(elapsed * 5) * 0.2
			return true
		end)
		task:Wake()
		frame.Destroying:Connect(function()
			task:Destroy()
		end)

		return frame
	end
end
