local Materials = require("@internal/path_tracer/materials")
local SceneBuilder = require("@internal/path_tracer/scene_builder")
local Util = require("@internal/path_tracer/util")

local read = Util.read

local FACES = {
	Front = { Vector3.new(0, 0, -1), Vector3.new(1, 0, 0), Vector3.new(0, 1, 0) },
	Back = { Vector3.new(0, 0, 1), Vector3.new(-1, 0, 0), Vector3.new(0, 1, 0) },
	Right = { Vector3.new(1, 0, 0), Vector3.new(0, 0, 1), Vector3.new(0, 1, 0) },
	Left = { Vector3.new(-1, 0, 0), Vector3.new(0, 0, -1), Vector3.new(0, 1, 0) },
	Top = { Vector3.new(0, 1, 0), Vector3.new(1, 0, 0), Vector3.new(0, 0, 1) },
	Bottom = { Vector3.new(0, -1, 0), Vector3.new(1, 0, 0), Vector3.new(0, 0, -1) },
}
local MAX_PROJECTED_TRIANGLES = 65536
local MAX_PROJECTED_TARGETS = 256
local BALL_RINGS = 24
local BALL_SEGMENTS = 48

local Decals = {}

function Decals.isDecal(object)
	return object:IsA("Decal") or object:IsA("ProjectedDecal")
end

function Decals.isVisible(decal)
	return read(decal, "Enabled", true) and decal.Transparency < 1 and decal.Texture ~= ""
end

local function span(vector, size)
	return math.abs(vector.X) * size.X + math.abs(vector.Y) * size.Y + math.abs(vector.Z) * size.Z
end

function Decals.addFace(builder, materials, decal, part)
	if SceneBuilder.remaining(builder) < 2 then
		return false
	end
	local face = FACES[decal.Face.Name] or FACES.Front
	local normal, horizontal, vertical = face[1], face[2], face[3]
	local size, frame = part.Size, part.CFrame
	local width, height = span(horizontal, size), span(vertical, size)
	local scaleU, scaleV, offsetU, offsetV = 1, 1, 0, 0
	if not decal.Stretch then
		local tileU, tileV = math.max(decal.StudsPerTileU, 1e-3), math.max(decal.StudsPerTileV, 1e-3)
		scaleU, scaleV = width / tileU, height / tileV
		offsetU, offsetV = decal.OffsetStudsU / tileU, decal.OffsetStudsV / tileV
	end
	local center = normal * (span(normal, size) * 0.5 + decal.ZOffset)
	local worldNormal = frame:VectorToWorldSpace(normal)
	local points, uvs = {}, {}
	for index, corner in ipairs({ { -0.5, 0.5 }, { 0.5, 0.5 }, { 0.5, -0.5 }, { -0.5, -0.5 } }) do
		local x, y = corner[1], corner[2]
		points[index] = frame:PointToWorldSpace(center + horizontal * (x * width) + vertical * (y * height))
		uvs[index] = { (0.5 - x) * scaleU + offsetU, (0.5 - y) * scaleV + offsetV }
	end
	if SceneBuilder.flatNormal(points[1], points[2], points[3]):Dot(worldNormal) < 0 then
		points[2], points[4], uvs[2], uvs[4] = points[4], points[2], uvs[4], uvs[2]
	end
	SceneBuilder.addPolygon(builder, Materials.addDecal(materials, decal, false), points, { worldNormal }, uvs)
	return true
end

local function clip(points, half)
	for _, axis in ipairs({ "X", "Y", "Z" }) do
		for side = -1, 1, 2 do
			local limit = half[axis]
			local kept = {}
			local previous = points[#points]
			local previousDistance = limit - previous[axis] * side
			for _, point in ipairs(points) do
				local distance = limit - point[axis] * side
				if (distance >= 0) ~= (previousDistance >= 0) then
					kept[#kept + 1] = previous
						+ (point - previous) * (previousDistance / (previousDistance - distance))
				end
				if distance >= 0 then
					kept[#kept + 1] = point
				end
				previous, previousDistance = point, distance
			end
			if #kept < 3 then
				return nil
			end
			points = kept
		end
	end
	return points
end

local function newProjector(builder, decal, materialIndex)
	return {
		Builder = builder,
		Material = materialIndex,
		Frame = decal.CFrame,
		Half = decal.Size * 0.5,
		Size = decal.Size,
		Offset = decal.ZOffset,
		LowestFacing = math.cos(math.rad(math.clamp(decal.MaxAngle, 0, 180))),
		Triangles = 0,
	}
end

local function outside(a, b, c, half)
	for _, axis in ipairs({ "X", "Y", "Z" }) do
		local limit = half[axis]
		if
			math.min(a[axis], b[axis], c[axis]) > limit
			or math.max(a[axis], b[axis], c[axis]) < -limit
		then
			return true
		end
	end
	return false
end

local function project(projector, a, b, c, center)
	if projector.Triangles >= MAX_PROJECTED_TRIANGLES or outside(a, b, c, projector.Half) then
		return
	end
	local normal = SceneBuilder.flatNormal(a, b, c)
	if normal.Magnitude < 0.5 or normal.Z < projector.LowestFacing then
		return
	end
	local points = clip({ a, b, c }, projector.Half)
	if not points or SceneBuilder.remaining(projector.Builder) < #points - 2 then
		return
	end
	local world, normals, uvs = {}, {}, {}
	for index, point in ipairs(points) do
		local facing = if center then (point - center).Unit else normal
		world[index] = projector.Frame:PointToWorldSpace(point + normal * projector.Offset)
		normals[index] = projector.Frame:VectorToWorldSpace(facing)
		uvs[index] = { point.X / projector.Size.X + 0.5, 0.5 - point.Y / projector.Size.Y }
	end
	SceneBuilder.addPolygon(projector.Builder, projector.Material, world, normals, uvs)
	projector.Triangles += 1
end

local function projectBall(projector, target)
	local center = projector.Frame:PointToObjectSpace(target.Position)
	local radius = target.BallRadius / (math.cos(math.pi / BALL_SEGMENTS) * math.cos(math.pi * 0.5 / BALL_RINGS))
	local function at(ring, segment)
		local polar, angle = math.pi * ring / BALL_RINGS, 2 * math.pi * segment / BALL_SEGMENTS
		local s = math.sin(polar) * radius
		return center + Vector3.new(s * math.cos(angle), s * math.sin(angle), math.cos(polar) * radius)
	end
	for ring = 0, BALL_RINGS - 1 do
		for segment = 0, BALL_SEGMENTS - 1 do
			local a, b = at(ring, segment), at(ring + 1, segment)
			local c, d = at(ring + 1, segment + 1), at(ring, segment + 1)
			project(projector, a, b, c, center)
			project(projector, a, c, d, center)
		end
	end
end

local function worldBounds(projector)
	local half = projector.Half
	local x, y, z, a, b, c, d, e, f, g, h, i = projector.Frame:GetComponents()
	local ex = math.abs(a) * half.X + math.abs(b) * half.Y + math.abs(c) * half.Z
	local ey = math.abs(d) * half.X + math.abs(e) * half.Y + math.abs(f) * half.Z
	local ez = math.abs(g) * half.X + math.abs(h) * half.Y + math.abs(i) * half.Z
	return { x - ex, y - ey, z - ez, x + ex, y + ey, z + ez }
end

local function nearbyTriangles(projector, target)
	local vertices, indices = projector.Builder.VertexBuffer, projector.Builder.IndexBuffer
	local readf32, readu32 = buffer.readf32, buffer.readu32
	local lowX, lowY, lowZ, highX, highY, highZ = table.unpack(worldBounds(projector))
	local found = {}
	for triangle = target.First, target.Last do
		local base = triangle * 12
		local a, b, c = readu32(indices, base) * 32, readu32(indices, base + 4) * 32, readu32(indices, base + 8) * 32
		local x1, x2, x3 = readf32(vertices, a), readf32(vertices, b), readf32(vertices, c)
		if math.min(x1, x2, x3) <= highX and math.max(x1, x2, x3) >= lowX then
			local z1, z2, z3 = readf32(vertices, a + 8), readf32(vertices, b + 8), readf32(vertices, c + 8)
			if math.min(z1, z2, z3) <= highZ and math.max(z1, z2, z3) >= lowZ then
				local y1, y2, y3 = readf32(vertices, a + 4), readf32(vertices, b + 4), readf32(vertices, c + 4)
				if math.min(y1, y2, y3) <= highY and math.max(y1, y2, y3) >= lowY then
					found[#found + 1] = triangle
				end
			end
		end
	end
	return found
end

local function projectTriangles(projector, target)
	local builder = projector.Builder
	local frame = projector.Frame
	local known = {}
	local function point(corner)
		local index = buffer.readu32(builder.IndexBuffer, corner * 4)
		local position = known[index]
		if not position then
			local offset = index * 32
			position = frame:PointToObjectSpace(Vector3.new(
				buffer.readf32(builder.VertexBuffer, offset),
				buffer.readf32(builder.VertexBuffer, offset + 4),
				buffer.readf32(builder.VertexBuffer, offset + 8)
			))
			known[index] = position
		end
		return position
	end
	for _, triangle in ipairs(nearbyTriangles(projector, target)) do
		project(projector, point(triangle * 3), point(triangle * 3 + 1), point(triangle * 3 + 2), nil)
	end
end

function Decals.addProjected(builder, materials, decal, targets)
	local projector = nil
	local half = decal.Size * 0.5
	local touched = 0
	for _, target in ipairs(targets) do
		local position = decal.CFrame:PointToObjectSpace(target.Position)
		if
			touched < MAX_PROJECTED_TARGETS
			and math.abs(position.X) <= half.X + target.Radius
			and math.abs(position.Y) <= half.Y + target.Radius
			and math.abs(position.Z) <= half.Z + target.Radius
		then
			touched += 1
			projector = projector or newProjector(builder, decal, Materials.addDecal(materials, decal, true))
			if target.BallRadius then
				projectBall(projector, target)
			else
				projectTriangles(projector, target)
			end
		end
	end
	return projector ~= nil and projector.Triangles > 0
end

return Decals
