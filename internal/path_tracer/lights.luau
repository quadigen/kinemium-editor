local Util = require("@internal/path_tracer/util")

local read = Util.read

local MAX_LIGHTS = 48
local FACE_DIRECTIONS = {
	Top = Vector3.new(0, 1, 0),
	Bottom = Vector3.new(0, -1, 0),
	Left = Vector3.new(-1, 0, 0),
	Right = Vector3.new(1, 0, 0),
	Front = Vector3.new(0, 0, -1),
	Back = Vector3.new(0, 0, 1),
}

local Lights = {}

function Lights.isLight(object)
	return object:IsA("PointLight") or object:IsA("SpotLight") or object:IsA("SurfaceLight")
end

function Lights.add(lights, light)
	if #lights >= MAX_LIGHTS or not read(light, "Enabled", false) then
		return
	end
	local brightness, range = read(light, "Brightness", 0), read(light, "Range", 0)
	local parent = light.Parent
	if brightness <= 0 or range <= 0 or not parent then
		return
	end
	local isPoint = light:IsA("PointLight")
	local direction = FACE_DIRECTIONS.Front
	local frame
	if parent:IsA("Attachment") then
		frame = parent.WorldCFrame
	elseif parent:IsA("BasePart") then
		frame = parent.CFrame
		local face = if isPoint then nil else read(light, "Face", nil)
		direction = face and FACE_DIRECTIONS[face.Name] or direction
	else
		return
	end
	local angle = if isPoint then 180 else math.clamp(read(light, "Angle", 180), 1, 179)
	local position = frame.Position
	local aim = Util.normalized(frame:VectorToWorldSpace(direction))
	local r, g, b = Util.colorToLinear(light.Color)
	lights[#lights + 1] = {
		position.X,
		position.Y,
		position.Z,
		range,
		r,
		g,
		b,
		brightness,
		aim.X,
		aim.Y,
		aim.Z,
		math.cos(math.rad(angle * 0.5)),
		math.cos(math.rad(angle * 0.4)),
		if isPoint then 0 else 1,
		if read(light, "Shadows", false) then 1 else 0,
		0,
	}
end

return Lights
