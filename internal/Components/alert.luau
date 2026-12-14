return function(ctx)
	local UI = ctx.UI

	local function variantColor(name, colors)
		if name == "success" then
			return colors.success
		elseif name == "warning" then
			return colors.warning
		elseif name == "error" or name == "destructive" then
			return colors.destructive or colors.error
		elseif name == "info" then
			return colors.accent
		end
		return colors.border
	end

	function UI.alert(parent, position, size, options)
		options = options or {}

		local colors = UI.tokens.color
		local padding = options.padding or UI.tokens.space.md
		local accent = variantColor(options.variant, colors)
		local frame = UI.frame(
			parent,
			position or UDim2.fromOffset(0, 0),
			size or UDim2.fromOffset(280, 52),
			options.color or colors.mutedSurface or colors.surfaceAlt,
			options.radius or UI.tokens.radius.sm,
			options.radius == nil and "sm" or nil
		)
		frame.Name = "Alert"
		UI.stroke(frame, options.borderColor or accent, 1, options.borderTransparency or 0)

		local textX = padding
		if options.icon then
			local iconSize = options.iconSize or 16
			UI.image(frame, options.icon, UDim2.fromOffset(padding, padding), UDim2.fromOffset(iconSize, iconSize))
			textX = padding + iconSize + UI.tokens.space.sm
		end

		local title = options.title
		local description = options.description or options.message
		local textWidth = UDim2.new(1, -(textX + padding), 0, UI.tokens.type.body + 2)
		local cursorY = padding

		if title then
			local titleLabel = UI.label(
				frame,
				title,
				UDim2.fromOffset(textX, cursorY),
				textWidth,
				options.titleSize or UI.tokens.type.body,
				options.titleColor or colors.text
			)
			pcall(function()
				local font = UI.tokens.font
				titleLabel.FontFace = Font.new(font.family, Enum.FontWeight.Bold, font.style)
			end)
			cursorY += (options.titleSize or UI.tokens.type.body) + UI.tokens.space.xs
		end

		if description then
			UI.label(
				frame,
				description,
				UDim2.fromOffset(textX, cursorY),
				UDim2.new(1, -(textX + padding), 0, UI.tokens.type.small + 4),
				options.descriptionSize or UI.tokens.type.small,
				options.descriptionColor or colors.subtext
			)
		end

		return frame
	end
end
