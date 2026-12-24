local Util = require("@internal/path_tracer/util")

local growBuffer = Util.growBuffer
local normalized = Util.normalized
local cross = Util.cross

local WHITE = 0xFFFFFFFF

local SceneBuilder = {}

function SceneBuilder.new(limit)
	return {
		VertexBuffer = buffer.create(4096 * 32),
		IndexBuffer = buffer.create(4096 * 12),
		TriMaterialBuffer = buffer.create(4096 * 4),
		ColorBuffer = nil,
		Spheres = {},
		Blocks = {},
		VertexCount = 0,
		IndexCount = 0,
		TriangleCount = 0,
		TriangleLimit = limit,
	}
end

function SceneBuilder.remaining(builder)
	return builder.TriangleLimit - builder.TriangleCount
end

function SceneBuilder.markBlock(builder, first, key)
	builder.Blocks[#builder.Blocks + 1] = { First = first, Count = builder.TriangleCount - first, Key = key }
end

function SceneBuilder.reserve(builder, vertexCount, triangleCount)
	builder.VertexBuffer = growBuffer(builder.VertexBuffer, (builder.VertexCount + vertexCount) * 32)
	builder.IndexBuffer = growBuffer(builder.IndexBuffer, builder.IndexCount * 4 + triangleCount * 12)
	builder.TriMaterialBuffer = growBuffer(builder.TriMaterialBuffer, (builder.TriangleCount + triangleCount) * 4)
end

local function writeVertex(target, offset, position, normal, u, v)
	buffer.writef32(target, offset, position.X)
	buffer.writef32(target, offset + 4, position.Y)
	buffer.writef32(target, offset + 8, position.Z)
	buffer.writef32(target, offset + 12, normal.X)
	buffer.writef32(target, offset + 16, normal.Y)
	buffer.writef32(target, offset + 20, normal.Z)
	buffer.writef32(target, offset + 24, u)
	buffer.writef32(target, offset + 28, v)
end

function SceneBuilder.addPolygon(builder, materialIndex, points, normals, uvs)
	local count = #points
	SceneBuilder.reserve(builder, count, count - 2)
	local base = builder.VertexCount
	for index = 1, count do
		local uv = uvs and uvs[index]
		writeVertex(
			builder.VertexBuffer,
			(base + index - 1) * 32,
			points[index],
			normals[index] or normals[1],
			if uv then uv[1] else 0,
			if uv then uv[2] else 0
		)
	end
	for corner = 1, count - 2 do
		local offset = builder.IndexCount * 4
		buffer.writeu32(builder.IndexBuffer, offset, base)
		buffer.writeu32(builder.IndexBuffer, offset + 4, base + corner)
		buffer.writeu32(builder.IndexBuffer, offset + 8, base + corner + 1)
		buffer.writeu32(builder.TriMaterialBuffer, builder.TriangleCount * 4, materialIndex)
		builder.IndexCount += 3
		builder.TriangleCount += 1
	end
	builder.VertexCount += count
end

function SceneBuilder.addSphere(builder, materialIndex, center, radius)
	local extent = Vector3.new(radius, radius, radius)
	builder.Spheres[builder.TriangleCount] = { center, radius }
	SceneBuilder.addPolygon(
		builder,
		materialIndex,
		{ center - extent, center + extent, center - extent },
		{ center },
		{ { radius, 0 } }
	)
end

local function writeColors(builder, mesh, vertexBase)
	if not mesh.Colors and not builder.ColorBuffer then
		return
	end
	local colors = builder.ColorBuffer
	local known = 0
	if colors then
		known = builder.ColoredVertices
	else
		colors = buffer.create(1024)
	end
	colors = growBuffer(colors, (vertexBase + mesh.VertexCount) * 4)
	for index = known, vertexBase - 1 do
		buffer.writeu32(colors, index * 4, WHITE)
	end
	if mesh.Colors then
		buffer.copy(colors, vertexBase * 4, mesh.Colors, 0, mesh.VertexCount * 4)
	else
		for index = vertexBase, vertexBase + mesh.VertexCount - 1 do
			buffer.writeu32(colors, index * 4, WHITE)
		end
	end
	builder.ColorBuffer = colors
	builder.ColoredVertices = vertexBase + mesh.VertexCount
end

local function skinVertex(skin, vertex, x, y, z, nx, ny, nz)
	local px, py, pz, qx, qy, qz = 0, 0, 0, 0, 0, 0
	for slot = vertex * 4 + 1, vertex * 4 + 4 do
		local weight = skin.Weights[slot]
		if weight > 0 then
			local m = skin.Matrices[skin.Joints[slot] + 1]
			px += weight * (m[1] * x + m[2] * y + m[3] * z + m[4])
			py += weight * (m[5] * x + m[6] * y + m[7] * z + m[8])
			pz += weight * (m[9] * x + m[10] * y + m[11] * z + m[12])
			qx += weight * (m[1] * nx + m[2] * ny + m[3] * nz)
			qy += weight * (m[5] * nx + m[6] * ny + m[7] * nz)
			qz += weight * (m[9] * nx + m[10] * ny + m[11] * nz)
		end
	end
	return px, py, pz, qx, qy, qz
end

function SceneBuilder.addMesh(builder, mesh, frame, scale, materialIndex, center, skin)
	local vertexCount = mesh.VertexCount
	local triangleCount = mesh.IndexCount // 3
	SceneBuilder.reserve(builder, vertexCount, triangleCount)
	local vertexBase = builder.VertexCount
	local source, stride = mesh.Vertices, mesh.Stride or 32
	local target = builder.VertexBuffer
	local readf32, writef32 = buffer.readf32, buffer.writef32
	local cx, cy, cz = 0, 0, 0
	if center then
		cx, cy, cz = center.X, center.Y, center.Z
	end
	local sx, sy, sz = scale.X, scale.Y, scale.Z
	local ix, iy, iz = 1 / math.max(sx, 1e-6), 1 / math.max(sy, 1e-6), 1 / math.max(sz, 1e-6)
	local fx, fy, fz, r00, r01, r02, r10, r11, r12, r20, r21, r22 = frame:GetComponents()
	for vertex = 0, vertexCount - 1 do
		local from = vertex * stride
		local to = (vertexBase + vertex) * 32
		local x, y, z = readf32(source, from), readf32(source, from + 4), readf32(source, from + 8)
		local nx, ny, nz = readf32(source, from + 12), readf32(source, from + 16), readf32(source, from + 20)
		if skin then
			x, y, z, nx, ny, nz = skinVertex(skin, vertex, x, y, z, nx, ny, nz)
		end
		x, y, z = (x - cx) * sx, (y - cy) * sy, (z - cz) * sz
		nx, ny, nz = nx * ix, ny * iy, nz * iz
		local wx = r00 * nx + r01 * ny + r02 * nz
		local wy = r10 * nx + r11 * ny + r12 * nz
		local wz = r20 * nx + r21 * ny + r22 * nz
		local length = math.sqrt(wx * wx + wy * wy + wz * wz)
		if length > 0 then
			wx, wy, wz = wx / length, wy / length, wz / length
		else
			wy = 1
		end
		writef32(target, to, r00 * x + r01 * y + r02 * z + fx)
		writef32(target, to + 4, r10 * x + r11 * y + r12 * z + fy)
		writef32(target, to + 8, r20 * x + r21 * y + r22 * z + fz)
		writef32(target, to + 12, wx)
		writef32(target, to + 16, wy)
		writef32(target, to + 20, wz)
		writef32(target, to + 24, readf32(source, from + 24))
		writef32(target, to + 28, readf32(source, from + 28))
	end
	writeColors(builder, mesh, vertexBase)
	builder.VertexCount += vertexCount

	local indices = mesh.Indices
	local indexTarget = builder.IndexBuffer
	for index = 0, triangleCount * 3 - 1 do
		local vertex = buffer.readu32(indices, index * 4)
		buffer.writeu32(
			indexTarget,
			(builder.IndexCount + index) * 4,
			vertexBase + (if vertex < vertexCount then vertex else 0)
		)
	end
	builder.IndexCount += triangleCount * 3
	for triangle = builder.TriangleCount, builder.TriangleCount + triangleCount - 1 do
		buffer.writeu32(builder.TriMaterialBuffer, triangle * 4, materialIndex)
	end
	builder.TriangleCount += triangleCount
end

function SceneBuilder.finish(builder)
	local function trimmed(source, bytes)
		local result = buffer.create(math.max(bytes, 4))
		if bytes > 0 then
			buffer.copy(result, 0, source, 0, bytes)
		end
		return result
	end
	local colors = nil
	if builder.ColorBuffer then
		local bytes = builder.VertexCount * 4
		colors = growBuffer(builder.ColorBuffer, bytes)
		for index = builder.ColoredVertices, builder.VertexCount - 1 do
			buffer.writeu32(colors, index * 4, WHITE)
		end
		colors = trimmed(colors, bytes)
	end
	return trimmed(builder.VertexBuffer, builder.VertexCount * 32),
		trimmed(builder.IndexBuffer, builder.IndexCount * 4),
		colors or buffer.create(4)
end

function SceneBuilder.flatNormal(a, b, c)
	return normalized(cross(b - a, c - a))
end

return SceneBuilder
