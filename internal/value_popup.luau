local UI = require("@internal/editor_ui")

local Popup = {}

local BUTTON_ROW = 46

Popup.buttonRow = BUTTON_ROW

function Popup.new(parent, position, width, height, title, options)
	local colors, tokens = UI.tokens.color, UI.tokens
	local popup = { connections = {} }
	local frame = UI.frame(parent, position, UDim2.fromOffset(width, height), colors.panelRaised, tokens.radius.md)
	frame.Name = "ValuePopup"
	UI.stroke(frame, colors.borderStrong, 1, 0)
	popup.frame = frame

	function popup.label(text, x, y, labelWidth, color, size)
		local label = UI.label(
			frame,
			text,
			UDim2.fromOffset(x, y),
			UDim2.fromOffset(labelWidth, 18),
			size or tokens.type.caption,
			color or colors.subtext
		)
		label.TextXAlignment = Enum.TextXAlignment.Left
		label.TextTruncate = Enum.TextTruncate.AtEnd
		return label
	end

	function popup.input(text, x, y, inputWidth, onCommit)
		local field = UI.input(frame, "", UDim2.fromOffset(x, y), UDim2.fromOffset(inputWidth, 20), {
			text = text,
			textSize = tokens.type.caption,
			textEditable = options.editable ~= false,
			focusColor = colors.accent,
			caretColor = colors.accent,
			selectionColor = colors.selection,
			radius = tokens.radius.xs,
		})
		field.FocusLost:Connect(function()
			if UI.isAlive(field) then
				onCommit(field.Text)
			end
		end)
		return field
	end

	function popup.dropdown(value, items, format, x, y, dropdownWidth, onChange)
		local button, _, controller = UI.dropdown(
			frame,
			value,
			UDim2.fromOffset(x, y),
			UDim2.fromOffset(dropdownWidth, 20),
			"builtin://icons/ArrowDown.svg",
			{
				items = items,
				format = format,
				showSearch = false,
				maxVisibleItems = 8,
				itemHeight = 20,
				menuWidth = math.max(dropdownWidth, 130),
				menuZIndex = 100500,
				textSize = tokens.type.caption,
				color = colors.input,
				hoverColor = colors.hover,
				pressedColor = colors.pressed,
				textColor = colors.subtext,
				borderColor = colors.border,
				menuColor = colors.panelRaised,
				enabled = options.editable ~= false,
				onChanged = onChange,
			}
		)
		return button, controller
	end

	function popup.track(connection)
		table.insert(popup.connections, connection)
	end

	popup.label(title, 10, 5, width - 20, colors.text, tokens.type.small)

	local half = math.floor((width - 28) / 2)
	UI.button(frame, "Cancel", UDim2.fromOffset(10, height - 36), UDim2.fromOffset(half, 26), options.onCancel, {
		variant = "secondary",
		textSize = 12,
	})
	UI.button(frame, "OK", UDim2.fromOffset(18 + half, height - 36), UDim2.fromOffset(half, 26), options.onConfirm, {
		variant = "primary",
		textSize = 12,
	})

	function popup.raise(root)
		for _, child in ipairs(root:GetDescendants()) do
			if child:IsA("GuiObject") and child.ZIndex < 100000 then
				child.ZIndex += 100001
			end
		end
	end

	function popup.finish()
		popup.raise(frame)
		frame.ZIndex = 100000
		frame.Destroying:Connect(function()
			for _, connection in ipairs(popup.connections) do
				connection:Disconnect()
			end
			if popup.onDestroy then
				popup.onDestroy()
			end
		end)
	end

	return popup
end

return Popup
