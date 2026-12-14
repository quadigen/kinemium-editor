return function(ctx)
	local UI = ctx.UI
	local shared = ctx.shared
	local UserInputService = game:GetService("UserInputService")
	local GuiService = game:GetService("GuiService")

	function UI.commandPalette(options)
		options = options or {}

		local colors = UI.tokens.color
		local items = options.items or {}
		local width = options.width or 440
		local rowHeight = options.rowHeight or (UI.metrics.propertyRow + 4)
		local inputHeight = UI.metrics.inputHeight

		local backdrop = UI.create("TextButton", {
			Name = "CommandBackdrop",
			Position = UDim2.fromOffset(0, 0),
			Size = UDim2.fromScale(1, 1),
			BackgroundColor3 = colors.scrim or colors.canvas,
			BackgroundTransparency = options.backdropTransparency or 0.55,
			BorderSizePixel = 0,
			Text = "",
			AutoButtonColor = false,
			ZIndex = 1,
			Visible = false,
		}, UI.contextMenuOverlay())

		local frame = UI.frame(
			UI.contextMenuOverlay(),
			UDim2.new(0.5, -width / 2, 0, options.offsetY or 80),
			UDim2.fromOffset(width, options.height or 300),
			options.color or colors.popover or colors.panelRaised,
			options.radius or UI.tokens.radius.md,
			options.radius == nil and "md" or nil
		)
		frame.Name = "CommandPalette"
		frame.ZIndex = 10
		frame.Visible = false
		UI.stroke(frame, options.borderColor or colors.border, 1, 0)

		local input = UI.input(
			frame,
			options.placeholder or "Type a command…",
			UDim2.fromOffset(8, 8),
			UDim2.new(1, -16, 0, inputHeight)
		)
		input.Name = "CommandInput"

		local listTop = 8 + inputHeight + 8
		local list = UI.scrollArea(
			frame,
			UDim2.fromOffset(4, listTop),
			UDim2.new(1, -8, 1, -(listTop + 8)),
			{ padding = 0 }
		)
		list.Name = "CommandList"
		list.BackgroundTransparency = 1

		local controller = {
			frame = frame,
			input = input,
			list = list,
			open = false,
			selectedIndex = 1,
			filtered = {},
		}

		local previousSelected = nil

		local function matches(item, query)
			if query == "" then
				return true
			end
			local haystack = string.lower(
				tostring(item.label or item.text or "") .. " " .. tostring(item.group or "") .. " " .. tostring(item.shortcut or "")
			)
			return string.find(haystack, query, 1, true) ~= nil
		end

		local function render()
			local query = string.lower(string.match(input.Text or "", "^%s*(.-)%s*$") or "")
			local filtered = {}
			for _, item in ipairs(items) do
				if matches(item, query) then
					filtered[#filtered + 1] = item
				end
			end
			controller.filtered = filtered

			if controller.selectedIndex > #filtered then
				controller.selectedIndex = math.max(1, #filtered)
			end
			if controller.selectedIndex < 1 then
				controller.selectedIndex = 1
			end

			UI.clear(list)

			if #filtered == 0 then
				local empty = UI.label(
					list,
					"No results found.",
					UDim2.fromOffset(8, 12),
					UDim2.new(1, -16, 0, 20),
					UI.tokens.type.small,
					colors.muted
				)
				empty.TextXAlignment = Enum.TextXAlignment.Center
				return
			end

			local y = 0
			local lastGroup = nil
			for index, item in ipairs(filtered) do
				if item.group and item.group ~= lastGroup then
					lastGroup = item.group
					UI.label(
						list,
						item.group,
						UDim2.fromOffset(10, y),
						UDim2.new(1, -20, 0, 18),
						UI.tokens.type.caption,
						colors.muted
					)
					y += 20
				end

				local capturedItem = item
				local capturedIndex = index
				local isSelected = index == controller.selectedIndex
				local button, label =
					UI.button(list, "", UDim2.fromOffset(2, y), UDim2.new(1, -4, 0, rowHeight), function()
						controller.selectedIndex = capturedIndex
						controller:Close()
						if capturedItem.command then
							capturedItem.command()
						end
						if options.onSelect then
							options.onSelect(capturedItem)
						end
					end, {
						color = isSelected and (colors.selection or colors.hover) or (colors.popover or colors.panel),
						hoverColor = colors.hover,
						pressedColor = colors.pressed,
						radius = UI.tokens.radius.sm,
						border = false,
						paddingX = 8,
						accessibleLabel = item.label or item.text,
					})
				label.Text = tostring(item.label or item.text or "")
				label.TextColor3 = isSelected and colors.text or (colors.popoverForeground or colors.text)

				if item.shortcut then
					local shortcut = UI.label(
						button,
						tostring(item.shortcut),
						UDim2.new(1, -92, 0, 3),
						UDim2.fromOffset(84, rowHeight - 6),
						UI.tokens.type.caption,
						colors.muted
					)
					shortcut.TextXAlignment = Enum.TextXAlignment.Right
				end

				y += rowHeight
			end
		end

		function controller.Open()
			if controller.open then
				return
			end
			if shared.openCommandPalette and shared.openCommandPalette ~= controller then
				shared.openCommandPalette.Close()
			end
			controller.open = true
			shared.openCommandPalette = controller
			pcall(function()
				previousSelected = GuiService.SelectedObject
			end)
			input.Text = ""
			controller.selectedIndex = 1
			backdrop.Visible = true
			frame.Visible = true
			render()
			pcall(function()
				input:CaptureFocus()
			end)
			if options.onOpen then
				options.onOpen(controller)
			end
		end

		function controller.Close()
			if not controller.open then
				return
			end
			controller.open = false
			frame.Visible = false
			backdrop.Visible = false
			if shared.openCommandPalette == controller then
				shared.openCommandPalette = nil
			end
			local restoreTarget = options.restoreFocusTo
			if restoreTarget and UI.isAlive(restoreTarget) then
				pcall(function()
					if restoreTarget:IsA("TextBox") then
						restoreTarget:CaptureFocus()
					else
						GuiService.SelectedObject = restoreTarget
					end
				end)
			elseif previousSelected and UI.isAlive(previousSelected) then
				pcall(function()
					GuiService.SelectedObject = previousSelected
				end)
			end
			previousSelected = nil
			if options.onClose then
				options.onClose(controller)
			end
		end

		function controller.Toggle()
			if controller.open then
				controller.Close()
			else
				controller.Open()
			end
		end

		function controller.IsOpen()
			return controller.open
		end

		function controller.SetItems(newItems)
			items = newItems or {}
			if controller.open then
				render()
			end
		end

		backdrop.Activated:Connect(function()
			controller.Close()
		end)

		input:GetPropertyChangedSignal("Text"):Connect(function()
			if controller.open then
				controller.selectedIndex = 1
				render()
			end
		end)

		local inputConnection = UserInputService.InputBegan:Connect(function(inputObject, gameProcessed)
			if not controller.open then
				return
			end
			local key = inputObject.KeyCode
			if key == Enum.KeyCode.Escape then
				controller.Close()
			elseif key == Enum.KeyCode.Down then
				controller.selectedIndex = math.min(#controller.filtered, controller.selectedIndex + 1)
				render()
			elseif key == Enum.KeyCode.Up then
				controller.selectedIndex = math.max(1, controller.selectedIndex - 1)
				render()
			elseif key == Enum.KeyCode.Return or key == Enum.KeyCode.KeypadEnter then
				local item = controller.filtered[controller.selectedIndex]
				if item then
					controller.Close()
					if item.command then
						item.command()
					end
					if options.onSelect then
						options.onSelect(item)
					end
				end
			end
		end)

		function controller.Destroy()
			controller.Close()
			inputConnection:Disconnect()
			backdrop:Destroy()
			frame:Destroy()
		end

		frame.Destroying:Connect(function()
			inputConnection:Disconnect()
			if UI.isAlive(backdrop) then
				backdrop:Destroy()
			end
		end)

		return controller
	end
end
