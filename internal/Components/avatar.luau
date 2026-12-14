return function(ctx)
	local UI = ctx.UI

	local function initialsFor(options)
		if options.initials then
			return tostring(options.initials)
		end
		local name = tostring(options.name or "")
		local letters = {}
		for word in name:gmatch("%S+") do
			letters[#letters + 1] = word:sub(1, 1):upper()
			if #letters >= 2 then
				break
			end
		end
		if #letters == 0 then
			return "?"
		end
		return table.concat(letters)
	end

	function UI.avatar(parent, position, size, options)
		options = options or {}

		local colors = UI.tokens.color
		local effectiveSize = size or UDim2.fromOffset(32, 32)
		local radius = options.radius
		if radius == nil then
			local diameter = math.min(effectiveSize.X.Offset, effectiveSize.Y.Offset)
			if diameter > 0 then
				radius = math.floor(diameter / 2)
			else
				radius = UI.tokens.radius.xl or UI.tokens.radius.md
			end
		end

		local frame = UI.frame(parent, position, effectiveSize, options.color or colors.accentSoft, radius)
		frame.Name = "Avatar"
		frame.ClipsDescendants = true

		local label = UI.label(
			frame,
			initialsFor(options),
			UDim2.fromOffset(0, 0),
			UDim2.fromScale(1, 1),
			options.textSize or UI.tokens.type.title,
			options.textColor or colors.text
		)
		label.TextXAlignment = Enum.TextXAlignment.Center

		if options.image then
			local image = UI.image(frame, options.image, UDim2.fromOffset(0, 0), UDim2.fromScale(1, 1))
			pcall(function()
				image.ScaleType = Enum.ScaleType.Crop
			end)
		end

		if options.name then
			UI.setAccessibleName(frame, options.name)
		end

		return frame, label
	end
end
