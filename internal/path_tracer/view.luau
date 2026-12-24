local Settings = require("@internal/path_tracer/settings")
local Util = require("@internal/path_tracer/util")

local Workspace = game:GetService("Workspace")

local POSITION_TOLERANCE = 1e-4
local FOV_TOLERANCE = 0.01
local VECTORS = { "Position", "Right", "Up", "Forward" }

local View = {}

function View.camera()
	local camera = Workspace.CurrentCamera
	if not camera then
		return nil
	end
	local frame = camera.CFrame
	return {
		Position = frame.Position,
		Right = frame.RightVector,
		Up = frame.UpVector,
		Forward = frame.LookVector,
		FieldOfView = camera.FieldOfView,
		FarPlane = camera.FarPlane,
	}
end

function View.moved(previous, camera)
	if not previous then
		return true
	end
	for _, key in ipairs(VECTORS) do
		local offset = camera[key] - previous[key]
		if math.max(math.abs(offset.X), math.abs(offset.Y), math.abs(offset.Z)) > POSITION_TOLERANCE then
			return true
		end
	end
	return math.abs(camera.FieldOfView - previous.FieldOfView) > FOV_TOLERANCE
end

local function lighting(key, default)
	local ok, value = pcall(function()
		return game:GetService("Lighting")[key]
	end)
	return if ok and type(value) == "number" then value else default
end

function View.lightingState()
	return lighting("ClockTime", 14), lighting("ExposureCompensation", 0)
end

function View.exposure()
	return Settings.Values.Exposure * 2 ^ lighting("ExposureCompensation", 0)
end

function View.sunDirection()
	local ok, direction = pcall(function()
		return game:GetService("Lighting"):GetSunDirection()
	end)
	if ok and typeof(direction) == "Vector3" and direction.Magnitude > 0.001 then
		return Util.normalized(direction)
	end
	local angle = math.rad((lighting("ClockTime", 14) % 24 - 12) * 15)
	return Util.normalized(Vector3.new(math.sin(angle), math.cos(angle), 0.35))
end

return View
