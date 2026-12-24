local SceneBuilder = require("@internal/path_tracer/scene_builder")
local Util = require("@internal/path_tracer/util")

local cross = Util.cross

local FLAT_SHAPES = {
	Block = {
		Stride = 5,
		Points = "-1 -1 1 0.375 1 -1 1 1 0.625 1 -1 1 -1 0.625 0.75 -1 -1 -1 0.375 0.75 1 1 -1 0.625 0.5 1 -1 -1 0.375 0.5 1 1 1 0.625 0.25 1 -1 1 0.375 0.25 -1 1 1 0.625 0 -1 -1 1 0.375 0 -1 -1 -1 0.125 0.5 -1 -1 1 0.125 0.25 -1 1 -1 0.875 0.5 -1 1 1 0.875 0.25",
		Triangles = "0 1 2 0 2 3 3 2 4 3 4 5 5 4 6 5 6 7 7 6 8 7 8 9 10 5 7 10 7 11 4 12 13 4 13 6",
	},
	Wedge = {
		Stride = 5,
		Points = "-1 1 1 0.625 1 -1 -1 1 0.125 0.25 1 -1 1 0.375 0.25 -1 -1 1 0.375 1 -1 1 -1 0.625 0.75 -1 -1 -1 0.375 0.75 -1 -1 -1 0.125 0.5 1 -1 -1 0.375 0.5",
		Triangles = "0 1 2 3 0 4 3 4 5 6 7 2 6 2 1 7 5 4 7 4 0 7 0 2",
	},
	CornerWedge = {
		Stride = 5,
		Points = "-1 -1 -1 0.375 1 -1 1 -1 0.625 1 1 1 -1 0.625 0.75 1 -1 -1 0.375 0.75 1 -1 -1 0.125 0.5 1 -1 1 0.375 0.5 -1 -1 1 0.375 0.25 -1 -1 -1 0.125 0.25 1 -1 1 0.375 0.25 -1 1 -1 0.625 0.75 1 -1 1 0 1 1 1 -1 0 1 -1 -1 1 0.375 1 -1 1 1 0.625 1 -1 -1 -1 0.375 0.75 -1 -1 -1 0.125 0.5 1 -1 -1 0.375 0.5 -1 -1 1 0.125 0.25 1 -1 -1 0 1",
		Triangles = "0 1 2 0 2 3 4 5 6 4 6 7 9 10 11 12 13 9 12 9 14 15 16 8 15 8 17 9 13 8 13 17 8 11 10 18",
	},
	Pyramid = {
		Stride = 5,
		Points = "-1 -1 -1 0.125 0.5 1 -1 -1 0.375 0.5 1 -1 1 0.375 0.25 -1 -1 1 0.125 0.25 0 1 0 0 1",
		Triangles = "0 1 2 0 2 3 4 3 2 2 1 4 0 4 1 3 4 0",
	},
	TriangleWedge = {
		Stride = 5,
		Points = "-1 -1 -1 0.125 0.5 -1 1 -1 0.625 0.75 1 -1 -1 0.375 0.5 1 -1 -1 0.125 0.5 1 -1 1 0.375 0.5 -1 -1 1 0.375 0.25 -1 -1 -1 0.125 0.25 -1 -1 1 0.125 0.25 -1 1 -1 0.625 1 1 -1 1 0.375 0.25 -1 1 -1 0 1",
		Triangles = "0 1 2 3 4 5 3 5 6 0 5 8 0 2 9 0 9 7 5 9 10 9 2 10",
	},
	Truss = {
		Stride = 3,
		Points = "-0.841 -1 -0.841 -0.841 -1 0.841 -1 -1 1 -1 -1 -1 -0.841 1 0.841 -0.841 1 -0.841 -1 1 -1 -1 1 1 0.841 -1 -0.841 1 -1 -1 0.841 1 -0.841 1 1 -1 0.841 -1 0.841 1 -1 1 0.841 1 0.841 1 1 1 -1 0.835 0.835 -1 -0.835 0.835 -1 0.835 -0.835 -1 -0.835 -0.835 -0.835 0.835 -1 -0.835 -0.835 -1 0.835 0.835 -1 0.835 -0.835 -1 1 0.835 -0.835 1 -0.835 -0.835 1 0.835 0.835 1 -0.835 0.835 0.835 0.835 1 0.835 -0.835 1 -0.835 0.835 1 -0.835 -0.835 1 0.841 0.835 -0.676 0.841 0.835 0.676 0.841 -0.835 -0.676 0.841 -0.835 0.676 0.676 0.835 0.841 -0.676 0.835 0.841 0.676 -0.835 0.841 -0.676 -0.835 0.841 -0.676 0.835 -0.841 0.676 0.835 -0.841 -0.676 -0.835 -0.841 0.676 -0.835 -0.841 -0.841 0.835 0.676 -0.841 0.835 -0.676 -0.841 -0.835 0.676 -0.841 -0.835 -0.676 -0.707 0.137 -0.872 -0.707 -0.137 -0.872 0.707 -0.137 -0.872 0.707 0.137 -0.872 -0.804 0.137 -0.969 0.804 0.137 -0.969 -0.804 -0.137 -0.969 0.804 -0.137 -0.969 0.872 0.137 -0.707 0.872 -0.137 -0.707 0.872 -0.137 0.707 0.872 0.137 0.707 0.969 0.137 -0.804 0.969 0.137 0.804 0.969 -0.137 -0.804 0.969 -0.137 0.804 -0.872 0.137 -0.707 -0.872 -0.137 -0.707 -0.969 0.137 -0.804 -0.969 -0.137 -0.804 -0.872 -0.137 0.707 -0.872 0.137 0.707 -0.969 -0.137 0.804 -0.969 0.137 0.804 -0.707 0.137 0.872 -0.707 -0.137 0.872 -0.804 0.137 0.969 -0.804 -0.137 0.969 0.707 -0.137 0.872 0.707 0.137 0.872 0.804 -0.137 0.969 0.804 0.137 0.969",
		Triangles = "0 1 2 0 2 3 4 5 6 4 6 7 8 0 3 8 3 9 5 10 11 5 11 6 12 8 9 12 9 13 10 14 15 10 15 11 1 12 13 1 13 2 14 4 7 14 7 15 2 7 16 2 16 17 7 6 18 7 18 16 6 3 19 6 19 18 3 2 17 3 17 19 3 6 20 3 20 21 6 11 22 6 22 20 11 9 23 11 23 22 9 3 21 9 21 23 9 11 24 9 24 25 11 15 26 11 26 24 15 13 27 15 27 26 13 9 25 13 25 27 13 15 28 13 28 29 15 7 30 15 30 28 7 2 31 7 31 30 2 13 29 2 29 31 14 10 32 14 32 33 10 8 34 10 34 32 8 12 35 8 35 34 12 14 33 12 33 35 4 14 36 4 36 37 14 12 38 14 38 36 12 1 39 12 39 38 1 4 37 1 37 39 10 5 40 10 40 41 5 0 42 5 42 40 0 8 43 0 43 42 8 10 41 8 41 43 5 4 44 5 44 45 4 1 46 4 46 44 1 0 47 1 47 46 0 5 45 0 45 47 34 35 27 34 27 25 48 49 50 48 50 51 33 32 24 33 24 26 52 48 51 52 51 53 42 43 23 42 23 21 54 52 53 54 53 55 41 40 20 41 20 22 49 54 55 49 55 50 46 47 19 46 19 17 56 57 58 56 58 59 45 44 16 45 16 18 60 56 59 60 59 61 38 39 31 38 31 29 62 60 61 62 61 63 37 36 28 37 28 30 57 62 63 57 63 58 35 33 59 35 59 58 33 26 61 33 61 59 26 27 63 26 63 61 27 35 58 27 58 63 32 34 57 32 57 56 34 25 62 34 62 57 25 24 60 25 60 62 24 32 56 24 56 60 43 41 51 43 51 50 41 22 53 41 53 51 22 23 55 22 55 53 23 43 50 23 50 55 40 42 49 40 49 48 42 21 54 42 54 49 21 20 52 21 52 54 20 40 48 20 48 52 47 45 64 47 64 65 45 18 66 45 66 64 18 19 67 18 67 66 19 47 65 19 65 67 44 46 68 44 68 69 46 17 70 46 70 68 17 16 71 17 71 70 16 44 69 16 69 71 39 37 72 39 72 73 37 30 74 37 74 72 30 31 75 30 75 74 31 39 73 31 73 75 36 38 76 36 76 77 38 29 78 38 78 76 29 28 79 29 79 78 28 36 77 28 77 79 68 70 67 68 67 65 70 71 66 70 66 67 71 69 64 71 64 66 69 68 65 69 65 64 76 78 75 76 75 73 78 79 74 78 74 75 79 77 72 79 72 74 77 76 73 77 73 72",
	},
}

local BALL_SCALE = 0.8563
local CAPSULE_HALF_HEIGHT = 1.776
local BALL_DIVISIONS = 16
local SECTORS = 48
local CAP_RINGS = 12
local BALL_GRID = {
	{ 0, 0.206, 0.426, 0.679, 1 },
	{ 0, 0.207, 0.427, 0.68, 1 },
	{ 0, 0.211, 0.434, 0.686, 1 },
	{ 0, 0.224, 0.456, 0.707, 1 },
	{ 0, 0.256, 0.518, 0.783, 1 },
}
local BALL_FACES = {
	{ Vector3.new(1, 0, 0), Vector3.new(0, 1, 0), Vector3.new(0, 0, -1), 0.375, 0.25 },
	{ Vector3.new(-1, 0, 0), Vector3.new(0, 1, 0), Vector3.new(0, 0, 1), 0.375, 0.75 },
	{ Vector3.new(0, 1, 0), Vector3.new(-1, 0, 0), Vector3.new(0, 0, -1), 0.625, 0.25 },
	{ Vector3.new(0, -1, 0), Vector3.new(1, 0, 0), Vector3.new(0, 0, -1), 0.125, 0.25 },
	{ Vector3.new(0, 0, 1), Vector3.new(0, 1, 0), Vector3.new(1, 0, 0), 0.375, 0 },
	{ Vector3.new(0, 0, -1), Vector3.new(0, 1, 0), Vector3.new(-1, 0, 0), 0.375, 0.5 },
}

local cache = {}

local function toMesh(builder)
	local vertices, indices = SceneBuilder.finish(builder)
	return {
		Vertices = vertices,
		VertexCount = builder.VertexCount,
		Indices = indices,
		IndexCount = builder.IndexCount,
	}
end

local function numbers(text)
	local result = {}
	for token in string.gmatch(text, "%S+") do
		result[#result + 1] = tonumber(token)
	end
	return result
end

local function flatShape(shape)
	local builder = SceneBuilder.new(math.huge)
	local data, corners = numbers(shape.Points), numbers(shape.Triangles)
	for first = 1, #corners, 3 do
		local points, uvs = {}, {}
		for corner = 0, 2 do
			local base = corners[first + corner] * shape.Stride
			points[corner + 1] = Vector3.new(data[base + 1], data[base + 2], data[base + 3])
			uvs[corner + 1] = if shape.Stride == 5 then { data[base + 4], data[base + 5] } else { 0, 0 }
		end
		SceneBuilder.addPolygon(
			builder,
			0,
			points,
			{ SceneBuilder.flatNormal(points[1], points[2], points[3]) },
			uvs
		)
	end
	return toMesh(builder)
end

local function ballOffset(along, across)
	local p, q = math.abs(along) * 4, math.abs(across) * 4
	local column, row = math.min(p // 1, 3), math.min(q // 1, 3)
	local s, t = p - column, q - row
	local low, high = BALL_GRID[row + 1], BALL_GRID[row + 2]
	local near = low[column + 1] * (1 - s) + low[column + 2] * s
	local far = high[column + 1] * (1 - s) + high[column + 2] * s
	return math.sign(along) * (near * (1 - t) + far * t)
end

local function ball()
	local builder = SceneBuilder.new(math.huge)
	for _, face in ipairs(BALL_FACES) do
		local outward = cross(face[2], face[3]):Dot(face[1]) > 0
		local function corner(column, row)
			local s, t = column / BALL_DIVISIONS, row / BALL_DIVISIONS
			local a, b = s * 2 - 1, t * 2 - 1
			local direction = (face[1] + face[2] * ballOffset(a, b) + face[3] * ballOffset(b, a)).Unit
			return direction, { face[4] + s * 0.25, face[5] + t * 0.25 }
		end
		for row = 0, BALL_DIVISIONS - 1 do
			for column = 0, BALL_DIVISIONS - 1 do
				local a, uvA = corner(column, row)
				local b, uvB = corner(column + 1, row)
				local c, uvC = corner(column + 1, row + 1)
				local d, uvD = corner(column, row + 1)
				if not outward then
					b, d, uvB, uvD = d, b, uvD, uvB
				end
				SceneBuilder.addPolygon(
					builder,
					0,
					{ a * BALL_SCALE, b * BALL_SCALE, c * BALL_SCALE, d * BALL_SCALE },
					{ a, b, c, d },
					{ uvA, uvB, uvC, uvD }
				)
			end
		end
	end
	return toMesh(builder)
end

local function cylinder()
	local builder = SceneBuilder.new(math.huge)
	local function rim(sector)
		local angle = 2 * math.pi * sector / SECTORS
		return math.cos(angle), math.sin(angle)
	end
	for sector = 0, SECTORS - 1 do
		local c1, s1 = rim(sector)
		local c2, s2 = rim(sector + 1)
		local n1, n2 = Vector3.new(0, c1, s1), Vector3.new(0, c2, s2)
		local u1, u2 = 0.5 - sector / SECTORS, 0.5 - (sector + 1) / SECTORS
		SceneBuilder.addPolygon(builder, 0, {
			Vector3.new(-1, c1, s1),
			Vector3.new(-1, c2, s2),
			Vector3.new(1, c2, s2),
			Vector3.new(1, c1, s1),
		}, { n1, n2, n2, n1 }, { { u1, 1 }, { u2, 1 }, { u2, 0 }, { u1, 0 } })
		local uv1, uv2 = { 0.5 - c1 * 0.5, 0.5 - s1 * 0.5 }, { 0.5 - c2 * 0.5, 0.5 - s2 * 0.5 }
		for _, side in ipairs({ -1, 1 }) do
			local center = Vector3.new(side, 0, 0)
			local a, b = Vector3.new(side, c1, s1), Vector3.new(side, c2, s2)
			local uvA, uvB = uv1, uv2
			if side < 0 then
				a, b, uvA, uvB = b, a, uv2, uv1
			end
			SceneBuilder.addPolygon(builder, 0, { center, a, b }, { center }, { { 0.5, 0.5 }, uvA, uvB })
		end
	end
	return toMesh(builder)
end

local function lathe(profile)
	local builder = SceneBuilder.new(math.huge)
	for step = 1, #profile - 1 do
		local low, high = profile[step], profile[step + 1]
		if not low.Break then
			for sector = 0, SECTORS - 1 do
				local points, normals = {}, {}
				local function add(ring, angle)
					local c, s = math.cos(angle), math.sin(angle)
					points[#points + 1] = Vector3.new(ring[1] * c, ring[2], ring[1] * s)
					normals[#normals + 1] = Vector3.new(ring[3] * c, ring[4], ring[3] * s)
				end
				local angle1 = 2 * math.pi * sector / SECTORS
				local angle2 = 2 * math.pi * (sector + 1) / SECTORS
				add(low, angle1)
				if high[1] > 1e-6 then
					add(high, angle1)
				end
				add(high, angle2)
				if low[1] > 1e-6 then
					add(low, angle2)
				end
				SceneBuilder.addPolygon(builder, 0, points, normals)
			end
		end
	end
	return toMesh(builder)
end

local function cone()
	local slope = 1 / math.sqrt(5)
	return lathe({
		{ 0, -1, 0, -1 },
		{ 1, -1, 0, -1, Break = true },
		{ 1, -1, 2 * slope, slope },
		{ 0, 1, 2 * slope, slope },
	})
end

local function capsule()
	local profile = {}
	local body = CAPSULE_HALF_HEIGHT - BALL_SCALE
	for side = -1, 1, 2 do
		for ring = 0, CAP_RINGS do
			local angle = math.pi * 0.5 * (if side < 0 then ring - CAP_RINGS else ring) / CAP_RINGS
			local c, s = math.max(math.cos(angle), 0), math.sin(angle)
			profile[#profile + 1] = { BALL_SCALE * c, side * body + BALL_SCALE * s, c, s }
		end
	end
	return lathe(profile)
end

local function torus()
	local profile = {}
	for ring = 0, CAP_RINGS * 2 do
		local angle = math.pi * ring / CAP_RINGS
		local c, s = math.cos(angle), math.sin(angle)
		profile[#profile + 1] = { 1 + 0.25 * c, 0.25 * s, c, s }
	end
	return lathe(profile)
end

local CURVED_SHAPES = {
	Ball = ball,
	Cylinder = cylinder,
	Cone = cone,
	Capsule = capsule,
	Torus = torus,
}

local Shapes = { BallScale = BALL_SCALE }

function Shapes.get(name)
	local mesh = cache[name]
	if not mesh then
		local curved = CURVED_SHAPES[name]
		mesh = if curved then curved() else flatShape(FLAT_SHAPES[name] or FLAT_SHAPES.Block)
		cache[name] = mesh
	end
	return mesh
end

function Shapes.addSolid(builder, name, frame, size, materialIndex, mapped)
	local half = size * 0.5
	local round = math.abs(half.X - half.Y) < 1e-3 and math.abs(half.X - half.Z) < 1e-3
	if name == "Ball" and not mapped then
		if round then
			SceneBuilder.addSphere(builder, materialIndex, frame.Position, half.X)
			return true
		end
		half /= BALL_SCALE
	end
	local mesh = Shapes.get(name)
	if mesh.IndexCount // 3 > SceneBuilder.remaining(builder) then
		return false
	end
	SceneBuilder.addMesh(builder, mesh, frame, half, materialIndex)
	return true
end

return Shapes
