return function(ctx)
	local UI = ctx.UI

	local function paddedFrame(parent, position, size, options, name)
		options = options or {}
		local frame = UI.create("Frame", {
			Name = name,
			Position = position or UDim2.fromOffset(0, 0),
			Size = size or UDim2.fromOffset(200, 40),
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
		}, parent)
		local padding = options.padding or UI.tokens.space.md
		if padding then
			UI.create("UIPadding", {
				PaddingLeft = UDim.new(0, padding),
				PaddingRight = UDim.new(0, padding),
				PaddingTop = UDim.new(0, options.paddingTop or padding),
				PaddingBottom = UDim.new(0, options.paddingBottom or padding),
			}, frame)
		end
		return frame
	end

	function UI.card(parent, position, size, options)
		options = options or {}

		local colors = UI.tokens.color

		local card = UI.frame(
			parent,
			position,
			size,
			options.color or colors.card or colors.surface,
			options.radius or UI.tokens.radius.md,
			options.radius == nil and "md" or nil
		)

		if options.backdrop == true then
			UI.backdrop(card, nil, nil, { transparency = options.backgroundTransparency })
		end

		if options.border ~= false then
			UI.stroke(
				card,
				options.borderColor or colors.border,
				options.borderThickness or 1,
				options.borderTransparency or 0
			)
		end

		if options.shadow then
			UI.create("UIShadow", {

				BlurRadius = UDim.new(0, options.shadowBlur or 10),

				Offset = UDim2.fromOffset(0, options.shadowOffset or 3),

				Spread = UDim2.fromOffset(0, 0),

				Color3 = options.shadowColor or colors.shadow or Color3.fromRGB(0, 0, 0),

				Transparency = options.shadowTransparency or 0.6,

				Enabled = true,
			}, card)
		end

		return card
	end

	function UI.cardHeader(parent, position, size, options)
		return paddedFrame(parent, position, size, options, "CardHeader")
	end

	function UI.cardContent(parent, position, size, options)
		return paddedFrame(parent, position, size, options, "CardContent")
	end

	function UI.cardFooter(parent, position, size, options)
		options = options or {}
		local footer = paddedFrame(parent, position, size, options, "CardFooter")
		if options.separator ~= false then
			local width = size and size.X.Offset or 0
			UI.separator(
				footer,
				UDim2.new(0, 0, 0, 0),
				UDim2.new(1, 0, 0, UI.metrics.strokeWidth or 1),
				options.separatorColor or UI.tokens.color.border
			)
			if width > 0 then
				local paddingObject = footer:FindFirstChild("UIPadding")
				if paddingObject then
					paddingObject.PaddingTop =
						UDim.new(0, UI.tokens.space.md + (UI.metrics.strokeWidth or 1))
				end
			end
		end
		return footer
	end

	function UI.cardTitle(parent, text, position, size, options)
		options = options or {}
		local colors = UI.tokens.color
		local label = UI.label(
			parent,
			text,
			position or UDim2.fromOffset(0, 0),
			size or UDim2.fromOffset(200, UI.tokens.type.title + 4),
			options.textSize or UI.tokens.type.title,
			options.textColor or colors.cardForeground or colors.text
		)
		pcall(function()
			local font = UI.tokens.font
			label.FontFace = Font.new(font.family, Enum.FontWeight.SemiBold, font.style)
		end)
		return label
	end

	function UI.cardDescription(parent, text, position, size, options)
		options = options or {}
		local colors = UI.tokens.color
		return UI.label(
			parent,
			text,
			position or UDim2.fromOffset(0, 0),
			size or UDim2.fromOffset(200, UI.tokens.type.small + 4),
			options.textSize or UI.tokens.type.small,
			options.textColor or colors.subtext
		)
	end

	function UI.cardAction(parent, position, size, options)
		return paddedFrame(parent, position, size, options, "CardAction")
	end
end
