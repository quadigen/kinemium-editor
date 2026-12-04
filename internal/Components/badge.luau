local TextService = game:GetService("TextService")

return function(ctx)
	local UI = ctx.UI
	local colors = UI.tokens.color

	local function measureTextWidth(text, textSize)
		local font = UI.tokens.font
		local ok, face = pcall(Font.new, font.family, font.weight, font.style)
		if ok then
			local measured, bounds = pcall(function()
					return TextService:GetTextSize(text, textSize, face, Vector2.new(10000, 1000))
				end)
			if measured then
				return math.ceil(bounds.X)
			end
		end
		return math.ceil((utf8.len(text) or #text) * textSize * 0.58)
	end

	function UI.badge(parent, text, position, options)
		options = options or {}

		local colors = UI.tokens.color
		local value = tostring(text or "")
		local textSize = options.textSize or UI.tokens.type.caption
		local paddingX = options.paddingX or 6
		local width = options.width or math.max(options.minWidth or 36, measureTextWidth(value, textSize) + paddingX * 2)

		local height = options.height or 18

		local frame = UI.frame(
			parent,
			position,
			UDim2.fromOffset(width, height),
			options.color or colors.accentSoft,
			options.radius or math.floor(height / 2)
		)

		local label = UI.label(
			frame,
			value,
			UDim2.fromOffset(paddingX, 0),
			UDim2.new(1, -paddingX * 2, 1, 0),
			textSize,
			options.textColor or colors.text
		)

		return frame, label
	end
end
