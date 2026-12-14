return function(ctx)
	local UI = ctx.UI

	function UI.toggleGroup(parent, position, options)
		options = options or {}

		local items = options.items or {}
		local gap = options.gap or UI.tokens.space.sm
		local vertical = options.orientation == "vertical"
		local itemSize = options.itemSize
		local itemHeight = UI.metrics.buttonHeight

		if not itemSize then
			itemSize = UDim2.fromOffset(options.itemWidth or 88, itemHeight)
		end

		local width = 0
		local height = 0
		for index = 1, #items do
			if vertical then
				height += itemSize.Y.Offset + (index > 1 and gap or 0)
				width = math.max(width, itemSize.X.Offset)
			else
				width += itemSize.X.Offset + (index > 1 and gap or 0)
				height = math.max(height, itemSize.Y.Offset)
			end
		end

		local container = UI.create("Frame", {
			Name = "ToggleGroup",
			Position = position or UDim2.fromOffset(0, 0),
			Size = options.size or UDim2.fromOffset(width, height),
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
		}, parent)

		local selected = {}
		local function normalizeSelection(value)
			local result = {}
			if type(value) == "table" then
				for _, id in ipairs(value) do
					result[id] = true
				end
			elseif value ~= nil then
				result[value] = true
			end
			return result
		end

		selected = normalizeSelection(options.selected or options.value or options.defaultSelected)

		local records = {}

		local controller = { container = container }

		local function currentValue()
			if options.multiple then
				local values = {}
				for _, item in ipairs(items) do
					if selected[item.id] then
						values[#values + 1] = item.id
					end
				end
				return values
			end
			for _, item in ipairs(items) do
				if selected[item.id] then
					return item.id
				end
			end
			return nil
		end

		local function repaint()
			for _, item in ipairs(items) do
				local record = records[item.id]
				if record then
					UI.setButtonState(record, selected[item.id] and "selected" or nil)
				end
			end
		end

		local function emit()
			if options.onChanged then
				options.onChanged(currentValue())
			end
			if options.onValueChange then
				options.onValueChange(currentValue())
			end
		end

		function controller.SetSelected(value)
			selected = normalizeSelection(value)
			repaint()
		end

		function controller.GetSelected()
			return currentValue()
		end

		function controller.GetValue()
			return currentValue()
		end

		local cursor = 0
		for _, item in ipairs(items) do
			local itemPosition
			if vertical then
				itemPosition = UDim2.fromOffset(0, cursor)
				cursor += itemSize.Y.Offset + gap
			else
				itemPosition = UDim2.fromOffset(cursor, 0)
				cursor += itemSize.X.Offset + gap
			end

			local capturedId = item.id
			local _, _, record = UI.button(
				container,
				item.text or item.label or "",
				itemPosition,
				item.size or itemSize,
				function()
					if options.multiple then
						selected[capturedId] = not selected[capturedId] or nil
					else
						local wasSelected = selected[capturedId] == true
						selected = {}
						if not wasSelected or not options.allowEmpty then
							selected[capturedId] = true
						end
					end
					repaint()
					emit()
				end,
				{
					variant = options.variant,
					size = options.sizeName or options.buttonSize,
					icon = item.icon,
					iconPosition = item.iconPosition,
					accessibleLabel = item.accessibleLabel or item.text or item.label,
					enabled = item.enabled,
				}
			)
			records[capturedId] = record
		end

		repaint()

		return container, controller
	end
end
