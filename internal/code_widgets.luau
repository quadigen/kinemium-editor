local UI = require("@internal/editor_ui")
local Values = require("@internal/code_values")
local World = require("@internal/cframe_widget")
local Tween = require("@internal/tween_widget")
local FontPicker = require("@internal/font_widget")
local Asset = require("@internal/asset_widget")

local Widgets = {}

local Sequence = {}

function Sequence.size(kind)
	return 336, kind == "ColorSequence" and 196 or 260
end

function Sequence.open(parent, position, source, options)
	local value = Values.parse(source)
	local kind = typeof(value)
	if kind ~= "ColorSequence" and kind ~= "NumberSequence" then
		return nil
	end
	return UI.sequenceEditor(parent, position, UDim2.fromOffset(Sequence.size(kind)), value, {
		isColor = kind == "ColorSequence",
		title = kind,
		onChange = function(nextValue)
			options.onChanged(Values.sequence(nextValue, source))
		end,
		onClose = options.onConfirm,
	})
end

local WIDGETS = {
	CFrame = World,
	Vector3 = World,
	Ray = World,
	Region3 = World,
	TweenInfo = Tween,
	Font = FontPicker,
	Asset = Asset,
	ColorSequence = Sequence,
	NumberSequence = Sequence,
}

function Widgets.size(kind)
	local widget = WIDGETS[kind]
	if widget == nil then
		return nil
	end
	return widget.size(kind)
end

function Widgets.open(kind, parent, position, source, options)
	return WIDGETS[kind].open(parent, position, source, options)
end

return Widgets
