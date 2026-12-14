return function(ctx)
	local UI = ctx.UI

	function UI.empty(parent, position, size, options)
		options = options or {}

		local colors = UI.tokens.color
		local container = UI.create("Frame", {
			Name = "Empty",
			Position = position or UDim2.fromOffset(0, 0),
			Size = size or UDim2.fromOffset(280, 160),
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
		}, parent)

		local cursorY = options.padding or UI.tokens.space.lg

		if options.icon then
			local iconSize = options.iconSize or 32
			local icon = UI.image(
				container,
				options.icon,
				UDim2.new(0.5, -(iconSize * 0.5), 0, cursorY),
				UDim2.fromOffset(iconSize, iconSize)
			)
			pcall(function()
				icon.ImageTransparency = options.iconTransparency or 0.35
			end)
			cursorY += iconSize + UI.tokens.space.md
		end

		if options.title then
			local titleHeight = (options.titleSize or UI.tokens.type.title) + 4
			local titleLabel = UI.label(
				container,
				options.title,
				UDim2.new(0.5, -140, 0, cursorY),
				UDim2.fromOffset(280, titleHeight),
				options.titleSize or UI.tokens.type.title,
				options.titleColor or colors.text
			)
			titleLabel.AnchorPoint = Vector2.new(0.5, 0)
			titleLabel.Position = UDim2.new(0.5, 0, 0, cursorY)
			titleLabel.Size = UDim2.new(1, -(UI.tokens.space.lg * 2), 0, titleHeight)
			titleLabel.TextXAlignment = Enum.TextXAlignment.Center
			pcall(function()
				local font = UI.tokens.font
				titleLabel.FontFace = Font.new(font.family, Enum.FontWeight.SemiBold, font.style)
			end)
			cursorY += titleHeight + UI.tokens.space.xs
		end

		if options.description then
			local descriptionHeight = (options.descriptionSize or UI.tokens.type.small) + 6
			local descriptionLabel = UI.label(
				container,
				options.description,
				UDim2.new(0.5, 0, 0, cursorY),
				UDim2.new(1, -(UI.tokens.space.lg * 2), 0, descriptionHeight),
				options.descriptionSize or UI.tokens.type.small,
				options.descriptionColor or colors.muted
			)
			descriptionLabel.AnchorPoint = Vector2.new(0.5, 0)
			descriptionLabel.TextXAlignment = Enum.TextXAlignment.Center
			cursorY += descriptionHeight + UI.tokens.space.md
		end

		if options.build then
			local content = UI.create("Frame", {
				Name = "Content",
				AnchorPoint = Vector2.new(0.5, 0),
				Position = UDim2.new(0.5, 0, 0, cursorY),
				Size = UDim2.new(1, 0, 0, 40),
				BackgroundTransparency = 1,
				BorderSizePixel = 0,
			}, container)
			options.build(content)
		end

		return container
	end
end
