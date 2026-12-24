local UserInputService = game:GetService("UserInputService")
local UI = require("@internal/editor_ui")
local Popup = require("@internal/value_popup")
local Values = require("@internal/code_values")

local Widget = {}

local WIDTH = 320
local VIEW_HEIGHT = 200
local FIELDS_LEFT = 72
local GRID_STEP = 4
local GRID_LINES = 13
local GRID_COLOR = Color3.fromRGB(120, 124, 132)
local PART_COLOR = Color3.fromRGB(196, 200, 208)

local AXIS = UI.axisColors

local ROTATIONS = {
	Angles = true,
	fromEulerAngles = true,
	fromEulerAnglesXYZ = true,
	fromEulerAnglesYXZ = true,
	fromOrientation = true,
}

local KINDS = { CFrame = true, Vector3 = true, vector = true, Ray = true, Region3 = true }

local ROWS = {
	CFrame = { "Position" },
	Vector3 = { "Position" },
	Size = { "Size" },
	Ray = { "Origin", "Direction" },
	Region3 = { "Min", "Max" },
}

local function isCFrame(value)
	return typeof(value) == "CFrame"
end

local function sameRotation(a, b)
	return (a.LookVector - b.LookVector).Magnitude < 1e-5 and (a.UpVector - b.UpVector).Magnitude < 1e-5
end

function Widget.read(source)
	local value = Values.parse(source)
	if value == nil or not KINDS[typeof(value)] then
		return nil
	end
	local state = { value = value, original = value, source = source }
	if not isCFrame(value) then
		return state
	end

	for name in string.gmatch(source, "CFrame%s*%.%s*([%w_]+)") do
		if ROTATIONS[name] then
			state.rotationName = name
			break
		end
	end

	local arguments, rest = string.match(source, "^CFrame%s*%.%s*new%s*%(([^%(%)]*)%)(.*)$")
	if arguments ~= nil then
		local _, commas = string.gsub(arguments, ",", "")
		local simple = commas == 2 or string.match(arguments, "^%s*$") ~= nil
		local factor = string.match(rest, "^%s*%*%s*(.*)$")
		local turned = factor and Values.parse(factor)
		if simple and (rest == "" or (isCFrame(turned) and turned.Position.Magnitude < 1e-6)) then
			state.rest = rest
		end
	elseif ROTATIONS[string.match(source, "^CFrame%s*%.%s*([%w_]+)")] and value.Position.Magnitude < 1e-6 then
		state.rotationOnly = true
		state.rest = " * " .. source
	end
	return state
end

local function rotationText(state)
	local x, y, z = state.value:ToOrientation()
	local parts, turned = {}, 0
	for index, angle in ipairs({ x, y, z }) do
		parts[index] = Values.angle(math.deg(angle))
		turned += parts[index] ~= "0" and 1 or 0
	end
	if turned == 0 then
		return nil
	end
	local name = state.rotationName or "Angles"
	if turned > 1 and name ~= "fromEulerAnglesYXZ" then
		name = "fromOrientation"
	end
	return "CFrame." .. name .. "(" .. table.concat(parts, ", ") .. ")"
end

function Widget.write(state)
	local value = state.value
	if value == state.original then
		return state.source
	end
	local kind = typeof(value)
	if kind == "Ray" then
		return "Ray.new(" .. Values.vector(value.Origin) .. ", " .. Values.vector(value.Direction) .. ")"
	elseif kind == "Region3" then
		return "Region3.new(" .. Values.vector(value.Min) .. ", " .. Values.vector(value.Max) .. ")"
	elseif kind ~= "CFrame" then
		return Values.vector(value)
	end
	local position = value.Position
	local numbers = { Values.number(position.X), Values.number(position.Y), Values.number(position.Z) }
	local text = "CFrame.new(" .. table.concat(numbers, ", ") .. ")"
	local moved = numbers[1] ~= "0" or numbers[2] ~= "0" or numbers[3] ~= "0"
	if state.rest ~= nil and sameRotation(value, state.original) then
		return state.rotationOnly and not moved and state.source or text .. state.rest
	end
	local rotation = rotationText(state)
	if rotation == nil then
		return text
	end
	return state.rotationOnly and not moved and rotation or text .. " * " .. rotation
end

local function makePart(parent, name, size, color, transparency)
	local part = Instance.new("Part")
	part.Name = name
	part.Anchored = true
	part.CanCollide = false
	part.Size = size
	part.Color = color
	part.Transparency = transparency or 0
	part.Material = Enum.Material.SmoothPlastic
	part.Parent = parent
	return part
end

local function clampSize(size)
	return Vector3.new(
		math.clamp(math.abs(size.X), 0.05, 2000),
		math.clamp(math.abs(size.Y), 0.05, 2000),
		math.clamp(math.abs(size.Z), 0.05, 2000)
	)
end

local function aim(from, to)
	local direction = to - from
	if direction.Magnitude < 1e-4 then
		return CFrame.new(from)
	end
	local up = math.abs(direction.Unit.Y) > 0.999 and Vector3.xAxis or Vector3.yAxis
	return CFrame.lookAt(from, to, up)
end

local ACTORS = {}

function ACTORS.CFrame(viewport)
	local part = makePart(viewport, "Part", Vector3.new(2, 2, 2), PART_COLOR)
	local axes = {
		{ makePart(viewport, "Right", Vector3.new(2, 0.14, 0.14), AXIS.X), CFrame.new(2, 0, 0) },
		{ makePart(viewport, "Up", Vector3.new(0.14, 2, 0.14), AXIS.Y), CFrame.new(0, 2, 0) },
		{ makePart(viewport, "Look", Vector3.new(0.14, 0.14, 2), AXIS.Z), CFrame.new(0, 0, -2) },
	}
	return function(value)
		part.CFrame = value
		for _, axis in ipairs(axes) do
			axis[1].CFrame = value * axis[2]
		end
		return value.Position, 15, value.Position
	end
end

function ACTORS.Vector3(viewport)
	local part = makePart(viewport, "Part", Vector3.new(2, 2, 2), PART_COLOR)
	return function(value)
		part.CFrame = CFrame.new(value)
		return value, 15, value
	end
end

function ACTORS.Size(viewport)
	local part = makePart(viewport, "Part", Vector3.new(2, 2, 2), PART_COLOR)
	return function(value)
		local size = clampSize(value)
		part.Size = size
		part.CFrame = CFrame.new(0, size.Y / 2, 0)
		return part.CFrame.Position, math.max(8, size.Magnitude * 2.2)
	end
end

function ACTORS.Ray(viewport)
	local origin = makePart(viewport, "Origin", Vector3.one, PART_COLOR)
	origin.Shape = Enum.PartType.Ball
	local shaft = makePart(viewport, "Shaft", Vector3.one, AXIS.X)
	local left = makePart(viewport, "Left", Vector3.one, AXIS.X)
	local right = makePart(viewport, "Right", Vector3.one, AXIS.X)
	return function(value)
		local from, direction = value.Origin, value.Direction
		local length = direction.Magnitude
		local scale = math.max(1, length / 14)
		local thickness = 0.14 * scale
		local tip = from + direction
		local frame = aim(from, tip)
		local head = math.min(1.1 * scale, math.max(length * 0.4, 0.05))
		origin.Size = Vector3.one * 0.7 * scale
		origin.CFrame = CFrame.new(from)
		shaft.Size = Vector3.new(thickness, thickness, math.max(length, 0.05))
		shaft.CFrame = frame * CFrame.new(0, 0, -length / 2)
		for side, part in pairs({ [-1] = left, [1] = right }) do
			part.Size = Vector3.new(thickness, thickness, head)
			part.CFrame = frame
				* CFrame.new(0, 0, -length)
				* CFrame.Angles(0, math.rad(32 * side), 0)
				* CFrame.new(0, 0, head / 2)
		end
		return from + direction / 2, math.max(12, length * 1.7), from
	end
end

function ACTORS.Region3(viewport)
	local volume = makePart(viewport, "Volume", Vector3.one, AXIS.Y, 0.75)
	local edges = {}
	for index = 1, 12 do
		edges[index] = makePart(viewport, "Edge", Vector3.one, AXIS.Y)
	end
	return function(value)
		local low, high = value.Min, value.Max
		local center, size = (low + high) / 2, clampSize(high - low)
		local thickness = math.max(0.08, size.Magnitude * 0.008)
		volume.Size = size
		volume.CFrame = CFrame.new(center)
		local index = 0
		for a = -1, 1, 2 do
			for b = -1, 1, 2 do
				edges[index + 1].Size = Vector3.new(size.X + thickness, thickness, thickness)
				edges[index + 1].CFrame = CFrame.new(center + Vector3.new(0, a * size.Y / 2, b * size.Z / 2))
				edges[index + 2].Size = Vector3.new(thickness, size.Y + thickness, thickness)
				edges[index + 2].CFrame = CFrame.new(center + Vector3.new(a * size.X / 2, 0, b * size.Z / 2))
				edges[index + 3].Size = Vector3.new(thickness, thickness, size.Z + thickness)
				edges[index + 3].CFrame = CFrame.new(center + Vector3.new(a * size.X / 2, b * size.Y / 2, 0))
				index += 3
			end
		end
		return center, math.max(8, size.Magnitude * 2)
	end
end

local function makeWorld(viewport, kind)
	local camera = Instance.new("Camera")
	camera.FieldOfView = 40
	camera.Parent = viewport
	viewport.CurrentCamera = camera

	local lines = {}
	for index = 1, GRID_LINES do
		lines[index] = {
			alongX = makePart(viewport, "GridX", Vector3.one, GRID_COLOR),
			alongZ = makePart(viewport, "GridZ", Vector3.one, GRID_COLOR),
			offset = index - (GRID_LINES + 1) / 2,
		}
	end
	local drop = makePart(viewport, "Drop", Vector3.new(0.05, 1, 0.05), Color3.fromRGB(150, 154, 162))
	local actor = ACTORS[kind](viewport)
	local world = { yaw = math.rad(35), pitch = math.rad(24), distance = 15, target = Vector3.zero }

	function world.look()
		local flat = math.cos(world.pitch)
		local direction =
			Vector3.new(math.sin(world.yaw) * flat, math.sin(world.pitch), math.cos(world.yaw) * flat)
		camera.CFrame = CFrame.lookAt(world.target + direction * world.distance, world.target)

		local step = GRID_STEP * 2 ^ math.max(0, math.ceil(math.log(world.distance / 30, 2)))
		local x = math.floor(world.target.X / step + 0.5) * step
		local z = math.floor(world.target.Z / step + 0.5) * step
		if step == world.gridStep and x == world.gridX and z == world.gridZ then
			return
		end
		world.gridStep, world.gridX, world.gridZ = step, x, z
		local span, thickness = step * (GRID_LINES - 1), 0.02 * step
		for _, line in ipairs(lines) do
			local offset = line.offset * step
			line.alongX.Size = Vector3.new(span, thickness, thickness)
			line.alongZ.Size = Vector3.new(thickness, thickness, span)
			line.alongX.CFrame = CFrame.new(x, 0, z + offset)
			line.alongZ.CFrame = CFrame.new(x + offset, 0, z)
			line.alongX.Color = z + offset == 0 and AXIS.X or GRID_COLOR
			line.alongZ.Color = x + offset == 0 and AXIS.Z or GRID_COLOR
		end
	end

	function world.place(value)
		local target, distance, anchor = actor(value)
		local height = anchor and math.abs(anchor.Y) or 0
		drop.Transparency = height > 1 and 0 or 1
		if anchor then
			drop.Size = Vector3.new(0.05, math.clamp(height, 0.05, 2000), 0.05)
			drop.CFrame = CFrame.new(anchor.X, anchor.Y / 2, anchor.Z)
		end
		world.target = target
		if not world.zoomed then
			world.distance = distance
		end
		world.look()
	end

	return world
end

function Widget.size(kind)
	local rows = (kind == "Vector3" or kind == "Size") and 1 or 2
	return WIDTH, 28 + VIEW_HEIGHT + 8 + UI.metrics.propertyRow * rows + Popup.buttonRow
end

function Widget.open(parent, position, source, options)
	local state = Widget.read(source)
	if state == nil or UI.valueFields == nil then
		return nil
	end

	local kind = typeof(state.value)
	if kind ~= "CFrame" and kind ~= "Ray" and kind ~= "Region3" then
		kind = options.sizing and "Size" or "Vector3"
	end
	local colors = UI.tokens.color
	local width, height = Widget.size(kind)
	local popup =
		Popup.new(parent, position, width, height, kind == "Size" and "Vector3" or kind, options)
	local frame = popup.frame

	local viewport = UI.create("ViewportFrame", {
		Name = "World",
		Position = UDim2.fromOffset(10, 28),
		Size = UDim2.fromOffset(width - 20, VIEW_HEIGHT),
		BackgroundColor3 = colors.input,
		BorderSizePixel = 0,
		Active = false,
		InputSink = false,
		Ambient = Color3.new(0.65, 0.65, 0.65),
		LightDirection = Vector3.new(-0.6, -1, -0.4),
		Shadows = false,
		PostProcessing = false,
	}, frame)
	UI.corner(viewport, UI.tokens.radius.sm)
	local world = makeWorld(viewport, kind)

	local pad = UI.create("TextButton", {
		Name = "Orbit",
		Text = "",
		Position = viewport.Position,
		Size = viewport.Size,
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		AutoButtonColor = false,
		Active = true,
		Selectable = false,
		InputSink = true,
	}, frame)

	local controllers, fields = {}, {}

	local function part(name)
		return ROWS[kind][2] and state.value[name] or state.value
	end

	local function refresh()
		for name, controller in pairs(controllers) do
			controller.refresh(part(name))
		end
	end

	local function apply(value)
		if not Values.finite(value) then
			return false
		end
		state.value = value
		world.place(value)
		options.onChanged(Widget.write(state))
		refresh()
		return true
	end

	local function applyPart(name, value)
		if kind == "Ray" then
			return apply(
				Ray.new(
					name == "Origin" and value or state.value.Origin,
					name == "Direction" and value or state.value.Direction
				)
			)
		elseif kind == "Region3" then
			return apply(
				Region3.new(name == "Min" and value or state.value.Min, name == "Max" and value or state.value.Max)
			)
		end
		return apply(value)
	end

	local top = 28 + VIEW_HEIGHT + 8
	local rowWidth = (width - 10 - FIELDS_LEFT) / 0.55
	for index, name in ipairs(ROWS[kind]) do
		local y = top + (index - 1) * UI.metrics.propertyRow
		popup.label(name, 10, y + 2, FIELDS_LEFT - 14)
		if kind == "CFrame" then
			popup.label("Rotation", 10, y + 2 + UI.metrics.propertyRow, FIELDS_LEFT - 14)
		end
		local row = UI.create("Frame", {
			Name = name,
			Position = UDim2.fromOffset(math.floor(FIELDS_LEFT - 6 - rowWidth * 0.45), y),
			Size = UDim2.fromOffset(math.floor(rowWidth), UI.metrics.propertyRow * (kind == "CFrame" and 2 or 1)),
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			Active = false,
			InputSink = false,
		}, frame)
		controllers[name] = UI.valueFields(row, part(name), function(value)
			return applyPart(name, value)
		end)
		for _, item in ipairs(row:GetDescendants()) do
			if item:IsA("TextBox") then
				table.insert(fields, item)
				item.TextEditable = options.editable ~= false
				item.FocusLost:Connect(function()
					task.defer(function()
						if UI.isAlive(frame) then
							refresh()
						end
					end)
				end)
			elseif item:IsA("TextButton") and options.editable == false then
				item.Active, item.Visible = false, false
			end
		end
	end

	local drag = nil
	pad.MouseButton1Down:Connect(function(x, y)
		drag = { x = x, y = y, yaw = world.yaw, pitch = world.pitch }
	end)
	popup.track(UserInputService.InputChanged:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseWheel then
			local mouse = UserInputService:GetMouseLocation()
			if viewport:ContainsPoint(mouse.X, mouse.Y) then
				world.zoomed = true
				world.distance = math.clamp(world.distance * (input.Position.Z > 0 and 0.88 or 1.14), 5, 5000)
				world.look()
			end
		elseif drag ~= nil and input.UserInputType == Enum.UserInputType.MouseMovement then
			world.yaw = drag.yaw - (input.Position.X - drag.x) * 0.01
			world.pitch = math.clamp(drag.pitch + (input.Position.Y - drag.y) * 0.01, -1.5, 1.5)
			world.look()
		end
	end))
	popup.track(UserInputService.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			drag = nil
		end
	end))

	popup.finish()
	world.place(state.value)
	return frame, { state = state, world = world, fields = fields, apply = apply }
end

return Widget
