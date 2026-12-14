return function(ctx)
	local UI = ctx.UI
	local hiddenAccessibleText = setmetatable({}, { __mode = "k" })

	function UI.setAccessibleName(target, label, hint)
		if target == nil or label == nil then
			return false
		end

		local name = tostring(label)
		if name == "" then
			return false
		end

		-- AccessibilityLabel is feature-detected for engine builds that expose it.
		pcall(function()
			target.AccessibilityLabel = name
		end)
		if hint ~= nil then
			pcall(function()
				target.AccessibilityHint = tostring(hint)
			end)
		end

		-- Icon-only controls keep their accessible name in the native button text;
		-- visible captions stay untouched.
		if target:IsA("TextButton") and (target.Text == "" or hiddenAccessibleText[target]) then
			hiddenAccessibleText[target] = true
			target.Text = name
			target.TextTransparency = 1
			target.TextSize = 1
			target.TextWrapped = false
		end

		return true
	end

	local function fallbackName(icon)
		local name = tostring(icon or "Icon button"):match("([^/]+)$") or "Icon button"
		name = name:gsub("%.[^%.]+$", ""):gsub("[-_]", " ")
		local known = {
			x = "Close", plus = "Add", refresh = "Refresh", grip = "Drag handle",
			chevron = "Expand or collapse", ["chevron-down"] = "Expand or collapse",
			["arrow-right"] = "Open", settings = "Settings", search = "Search",
			filter = "Filter", trash = "Delete", trash2 = "Delete",
		}
		return known[name:lower()] or name:gsub("^%l", string.upper)
	end

	function UI.iconButton(parent, icon, position, size, callback, options)
		options = options or {}

		local button, _, record = UI.button(parent, "", position, size, callback, options)
		UI.setAccessibleName(button, options.accessibleLabel or options.name or fallbackName(icon), options.accessibleHint)

		local iconSizes = { ["icon-xs"] = 12, ["icon-sm"] = 14, icon = 16, ["icon-lg"] = 20 }
		local iconSize = options.iconSize or (type(options.size) == "string" and iconSizes[options.size]) or 16

		if record then
			record.iconSize = iconSize
		end

		local image = nil
		if not options.loading then
			image = UI.image(
				button,
				icon,
				UDim2.new(0.5, -math.floor(iconSize / 2), 0.5, -math.floor(iconSize / 2)),
				UDim2.fromOffset(iconSize, iconSize)
			)
			if record then
				record.iconFrame = image
				if not record.enabled then
					pcall(function()
						image.ImageTransparency = 0.6
					end)
				end
			end
		end

		return button, record, image
	end
end
