local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local UI = require("@internal/editor_ui")
local Popup = require("@internal/value_popup")
local Values = require("@internal/code_values")

local Widget = {}

local WIDTH = 320
local PLOT_HEIGHT = 130
local SEGMENTS = 72
local LOW, HIGH = -0.45, 1.45

local STYLES = {
	"Linear",
	"Sine",
	"Quad",
	"Cubic",
	"Quart",
	"Quint",
	"Exponential",
	"Circular",
	"Back",
	"Bounce",
	"Elastic",
}
local DIRECTIONS = { "In", "Out", "InOut" }

function Widget.size()
	return WIDTH, 28 + PLOT_HEIGHT + 34 + 4 * 26 + Popup.buttonRow
end

function Widget.write(state)
	local parts = {
		Values.number(state.time),
		"Enum.EasingStyle." .. state.style,
		"Enum.EasingDirection." .. state.direction,
		tostring(state.repeats),
		tostring(state.reverses),
		Values.number(state.delay),
	}
	local defaults = { nil, "Enum.EasingStyle.Quad", "Enum.EasingDirection.Out", "0", "false", "0" }
	local count = 6
	while count > 1 and parts[count] == defaults[count] do
		count -= 1
	end
	return "TweenInfo.new(" .. table.concat(parts, ", ", 1, count) .. ")"
end

function Widget.progress(state, elapsed)
	local duration = math.max(state.time, 0.05)
	local cycle = state.delay + duration * (state.reverses and 2 or 1)
	local total = state.repeats >= 0 and cycle * (state.repeats + 1) or math.huge
	local moment = total == math.huge and elapsed or elapsed % (total + 0.6)
	if moment >= total then
		return state.reverses and 0 or 1
	end
	local within = moment % cycle - state.delay
	if within <= 0 then
		return 0
	end
	local alpha = within / duration
	return alpha <= 1 and alpha or math.max(0, 2 - alpha)
end

function Widget.open(parent, position, source, options)
	local info = Values.parse(source)
	if typeof(info) ~= "TweenInfo" then
		return nil
	end
	local state = {
		time = info.Time,
		style = info.EasingStyle.Name,
		direction = info.EasingDirection.Name,
		repeats = info.RepeatCount,
		reverses = info.Reverses,
		delay = info.DelayTime,
	}

	local colors = UI.tokens.color
	local width, height = Widget.size()
	local popup = Popup.new(parent, position, width, height, "TweenInfo", options)
	local frame = popup.frame

	local plot = UI.frame(
		frame,
		UDim2.fromOffset(10, 28),
		UDim2.fromOffset(width - 20, PLOT_HEIGHT),
		colors.input,
		UI.tokens.radius.sm
	)
	plot.ClipsDescendants = true
	local plotWidth = width - 20

	local function point(alpha, value)
		return 8 + alpha * (plotWidth - 16), (HIGH - value) / (HIGH - LOW) * PLOT_HEIGHT
	end
	for _, value in ipairs({ 0, 1 }) do
		local _, y = point(0, value)
		UI.frame(plot, UDim2.fromOffset(8, y), UDim2.fromOffset(plotWidth - 16, 1), colors.border, 0)
	end

	local segments = {}
	for index = 1, SEGMENTS do
		segments[index] = UI.frame(plot, UDim2.new(), UDim2.fromOffset(2, 2), colors.accent, 0)
		segments[index].AnchorPoint = Vector2.new(0.5, 0.5)
	end
	local marker = UI.frame(plot, UDim2.new(), UDim2.fromOffset(8, 8), colors.text, 4)

	local track = UI.frame(
		frame,
		UDim2.fromOffset(10, 28 + PLOT_HEIGHT + 8),
		UDim2.fromOffset(width - 20, 16),
		colors.input,
		UI.tokens.radius.sm
	)
	track.ClipsDescendants = true
	local mover = UI.frame(track, UDim2.new(), UDim2.fromOffset(12, 12), colors.accent, 3)

	local function sample(alpha)
		return TweenService:GetValue(alpha, Enum.EasingStyle[state.style], Enum.EasingDirection[state.direction])
	end

	local function drawCurve()
		for index, segment in ipairs(segments) do
			local x, y = point((index - 1) / SEGMENTS, sample((index - 1) / SEGMENTS))
			local nextX, nextY = point(index / SEGMENTS, sample(index / SEGMENTS))
			local dx, dy = nextX - x, nextY - y
			segment.Position = UDim2.fromOffset((x + nextX) / 2, (y + nextY) / 2)
			segment.Size = UDim2.fromOffset(math.sqrt(dx * dx + dy * dy) + 1, 2)
			segment.Rotation = math.deg(math.atan2(dy, dx))
		end
	end

	local started = os.clock()
	local function animate()
		local alpha = Widget.progress(state, os.clock() - started)
		local value = sample(alpha)
		local x, y = point(alpha, value)
		marker.Position = UDim2.fromOffset(x - 4, y - 4)
		mover.Position = UDim2.fromOffset(40 + value * (width - 20 - 92), 2)
	end

	local fields = {}
	local function refresh()
		fields.time.Text = Values.number(state.time)
		fields.delay.Text = Values.number(state.delay)
		fields.repeats.Text = tostring(state.repeats)
	end

	local function changed()
		started = os.clock()
		drawCurve()
		refresh()
		options.onChanged(Widget.write(state))
	end

	local function number(key, minimum, whole)
		return function(text)
			local value = tonumber(text)
			if value ~= nil and value == value and value >= minimum and value <= 1e6 then
				value = whole and math.floor(value) or value
				if value ~= state[key] then
					state[key] = value
					changed()
					return
				end
			end
			refresh()
		end
	end

	local top = 28 + PLOT_HEIGHT + 34
	local middle = 166
	popup.label("Style", 10, top + 1, 56)
	popup.dropdown(state.style, STYLES, nil, 70, top, 86, function(value)
		state.style = value
		changed()
	end)
	popup.label("Direction", middle, top + 1, 60)
	popup.dropdown(state.direction, DIRECTIONS, nil, middle + 58, top, width - middle - 68, function(value)
		state.direction = value
		changed()
	end)

	popup.label("Time", 10, top + 27, 56)
	fields.time = popup.input("", 70, top + 26, 86, number("time", 0))
	popup.label("Delay", middle, top + 27, 60)
	fields.delay = popup.input("", middle + 58, top + 26, width - middle - 68, number("delay", 0))

	popup.label("Repeat", 10, top + 53, 56)
	fields.repeats = popup.input("", 70, top + 52, 86, number("repeats", -1, true))
	popup.label("Reverses", middle, top + 53, 60)
	UI.switch(frame, UDim2.fromOffset(middle + 58, top + 53), state.reverses, function(value)
		state.reverses = value
		changed()
	end, { enabled = options.editable ~= false })

	popup.label("Repeat -1 loops forever.", 10, top + 79, width - 20, colors.muted)

	popup.track(RunService.RenderStepped:Connect(animate))
	popup.finish()
	drawCurve()
	refresh()
	animate()
	return frame, { state = state, fields = fields, changed = changed }
end

return Widget
