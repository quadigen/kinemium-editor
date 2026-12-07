return function(ctx)
	local UI = ctx.UI

	function UI.group(parent, position, size, options)
		options = options or {}

		local group = UI.frame(
			parent,
			position,
			size,
			options.color or UI.tokens.color.surface,
			options.radius or UI.tokens.radius.md
		)

		group.ClipsDescendants = true
		if options.backdrop == true then
			UI.backdrop(group, options.backdropProperties, nil, {
				transparency = options.backgroundTransparency,
			})
		end

		return group
	end
end
