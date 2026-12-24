local Util = {}

function Util.cross(a, b)
	return Vector3.new(a.Y * b.Z - a.Z * b.Y, a.Z * b.X - a.X * b.Z, a.X * b.Y - a.Y * b.X)
end

function Util.normalized(vector)
	local magnitude = vector.Magnitude
	return if magnitude > 0 then vector / magnitude else vector
end

local function channelToLinear(value)
	if value <= 0.04045 then
		return value / 12.92
	end
	return ((value + 0.055) / 1.055) ^ 2.4
end

function Util.colorToLinear(color)
	return channelToLinear(color.R), channelToLinear(color.G), channelToLinear(color.B)
end

function Util.read(object, key, default)
	local ok, value = pcall(function()
		return object[key]
	end)
	return if ok and value ~= nil then value else default
end

function Util.growBuffer(source, neededBytes)
	local size = buffer.len(source)
	if neededBytes <= size then
		return source
	end
	local grown = buffer.create(math.max(size * 2, neededBytes, 256))
	buffer.copy(grown, 0, source, 0, size)
	return grown
end

return Util
