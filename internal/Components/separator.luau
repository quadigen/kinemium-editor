return function(ctx)
	local UI = ctx.UI

	function UI.separator(parent, position, size, color, options)
		options = options or {}
		local thickness = options.thickness or UI.metrics.strokeWidth or 1
		local effectiveSize = size
		if not effectiveSize then
			if options.orientation == "vertical" then
				effectiveSize = UDim2.fromOffset(thickness, options.length or 100)
			else
				effectiveSize = UDim2.fromOffset(options.length or 100, thickness)
			end
		end
		local separator = UI.frame(parent, position, effectiveSize, color or UI.tokens.color.border)
		separator.Name = "Separator"
		return separator
	end
end
