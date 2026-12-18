return function(ctx)
	local UI = ctx.UI

	function UI.group(parent, position, size, options)
		options = options or {}

		local function styleFor(variant)
			if variant == "card" then
				return {
					color = options.color or UI.tokens.color.surface,
					radius = options.radius or UI.tokens.radius.md,
					transparency = options.backgroundTransparency or 0,
				}
			end

			return {
				color = options.color or UI.tokens.color.panel,
				radius = options.radius or 0,
				transparency = options.backgroundTransparency or 1,
			}
		end

		local variant = options.variant or UI.variant("group")
		local style = styleFor(variant)

		local group = UI.frame(parent, position, size, style.color, style.radius)

		group.BackgroundTransparency = style.transparency
		group.ClipsDescendants = true
		if options.backdrop == true then
			UI.backdrop(group, options.backdropProperties, nil, {
				transparency = options.backgroundTransparency,
			})
		end

		if options.variant == nil then
			UI.registerLayoutRestyler(group, function(layout)
				local nextStyle = styleFor(layout.group or variant)

				if options.color == nil then
					group.BackgroundColor3 = nextStyle.color
				end

				group.BackgroundTransparency = nextStyle.transparency

				if options.radius == nil then
					local corner = group:FindFirstChildOfClass("UISquircle")
						or group:FindFirstChildOfClass("UICorner")
						or UI.corner(group, nextStyle.radius)
					UI.setCornerRadius(corner, nextStyle.radius)
				end
			end)
		end

		return group
	end
end
