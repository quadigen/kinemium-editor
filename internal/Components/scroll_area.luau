return function(ctx)
	local UI = ctx.UI

	function UI.scrollArea(parent, position, size, options)
		options = options or {}

		local colors = UI.tokens.color
		local scroll = UI.create("ScrollingFrame", {
			Name = options.name or "ScrollArea",
			Position = position or UDim2.fromOffset(0, 0),
			Size = size or UDim2.fromOffset(200, 200),
			BackgroundColor3 = options.color or colors.panel,
			BackgroundTransparency = options.bgTransparency or 1,
			BorderSizePixel = 0,
			CanvasSize = options.canvasSize or UDim2.new(1, 0, 0, 0),
			CanvasPosition = options.canvasPosition or Vector2.new(0, 0),
			AutomaticCanvasSize = options.automaticCanvasSize
				or (options.canvasSize and Enum.AutomaticSize.None or Enum.AutomaticSize.Y),
			ScrollingEnabled = options.scrollingEnabled,
			ScrollingDirection = options.scrollingDirection,
			ScrollBarThickness = options.scrollBarThickness or 5,
			ScrollBarImageColor3 = options.scrollBarColor or colors.subtext,
			ScrollBarImageTransparency = options.scrollBarTransparency or 0.4,
			ScrollBarAutoHide = options.scrollBarAutoHide ~= false,
			ClipsDescendants = true,
		}, parent)

		if options.padding ~= false then
			local padding = options.padding or UI.tokens.space.sm
			UI.create("UIPadding", {
				PaddingLeft = UDim.new(0, padding),
				PaddingRight = UDim.new(0, padding),
				PaddingTop = UDim.new(0, padding),
				PaddingBottom = UDim.new(0, padding),
			}, scroll)
		end

		return scroll
	end
end
