return function(ctx)
	local UI = ctx.UI

	function UI.backdrop(parent, radius, TintColor3, options)
		local properties = {}
		if type(radius) == "table" then
			properties = radius
			if options == nil and type(TintColor3) == "table" then
				options = TintColor3
			end
		else
			if radius ~= nil then properties.BlurRadius = radius end
			if TintColor3 ~= nil then properties.TintColor3 = TintColor3 end
		end
		return UI.manageBackdropSurface(parent, properties, options, false)
	end
end
