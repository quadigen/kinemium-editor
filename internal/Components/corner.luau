return function(ctx)
	local UI = ctx.UI
	local shared = ctx.shared

	function UI.squircleRadius(radius)
		return math.floor((radius or 0) * 2.2 + 0.5)
	end

	function UI.corner(parent, radius, role)
		local corner = UI.create("UISquircle", {
			Radius = UDim.new(0, UI.squircleRadius(radius or UI.tokens.radius.sm)),
			Exponent = 4,
		}, parent)
		if role and UI.tokens.radius[role] ~= nil then
			shared.themeCornerRoles[corner] = role
		end
		return corner
	end

	function UI.setCornerRadius(corner, radius)
		if corner then
			pcall(function()
				if corner:IsA("UISquircle") then
					corner.Radius = UDim.new(0, UI.squircleRadius(radius))
				else
					corner.CornerRadius = UDim.new(0, radius)
				end
			end)
		end
	end
end
