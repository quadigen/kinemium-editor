return function(ctx)
	local UI = ctx.UI
	local colors = UI.tokens.color

	function UI.sectionHeader(parent, text, position, size, options)
		options = options or {}

		local colors = UI.tokens.color

		local container = UI.frame(
			parent,
			position,
			size or UDim2.new(1, 0, 0, UI.metrics.sectionRow),
			options.headerColor or colors.panelRaised
		)

		local variant = options.variant or UI.variant("group")

		container.BackgroundTransparency = options.transparent and 1
			or (variant ~= "card" and options.headerColor == nil and 1 or 0)

		if options.variant == nil and not options.transparent then
			UI.registerLayoutRestyler(container, function(layout)
				local nextVariant = layout.group or variant

				container.BackgroundTransparency = nextVariant == "card" and 0 or 1

				if options.headerColor == nil then
					container.BackgroundColor3 = nextVariant == "flat" and colors.surfaceAlt or colors.panelRaised
				end
			end)
		end

		local label = UI.label(
			container,
			text,
			UDim2.fromOffset(UI.tokens.space.md, 2),
			UDim2.new(1, -UI.tokens.space.md * 2, 1, -3),
			options.textSize or UI.tokens.type.small,
			options.textColor or colors.text
		)

		if options.separator ~= false then
			UI.separator(
				container,
				UDim2.new(0, UI.tokens.space.sm, 1, -1),
				UDim2.new(1, -UI.tokens.space.sm * 2, 0, 1),
				options.separatorColor or colors.border
			)
		end

		return container, label
	end
end
